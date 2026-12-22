"""In-memory stand-in for the slice of the MLflow REST API that housing.registry uses.

Mirrors real MLflow 3 behaviour where the client depends on it, including the 400
INVALID_PARAMETER_VALUE "... not found" answer for a missing alias.
"""

from __future__ import annotations

import json
import threading
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer
from urllib.parse import parse_qs, urlparse

API = "/api/2.0/mlflow/"
ARTIFACTS = "/api/2.0/mlflow-artifacts/artifacts/"


class FakeMlflow:
    def __init__(self):
        self.experiments: dict[str, str] = {}
        self.runs: dict[str, dict] = {}
        self.artifacts: dict[str, bytes] = {}
        self.models: dict[str, dict] = {}
        self._server = ThreadingHTTPServer(("127.0.0.1", 0), self._handler())
        self.url = f"http://127.0.0.1:{self._server.server_port}"

    def __enter__(self):
        threading.Thread(target=self._server.serve_forever, daemon=True).start()
        return self

    def __exit__(self, *exc):
        self._server.shutdown()

    # ---------- request handling ----------
    def _handler(self):
        fake = self

        class Handler(BaseHTTPRequestHandler):
            def log_message(self, *args):  # keep test output quiet
                pass

            def _send(self, code: int, body):
                raw = body if isinstance(body, bytes) else json.dumps(body).encode()
                self.send_response(code)
                self.send_header("content-length", str(len(raw)))
                self.end_headers()
                self.wfile.write(raw)

            def _body(self) -> bytes:
                return self.rfile.read(int(self.headers.get("content-length", 0)))

            def do_GET(self):
                url = urlparse(self.path)
                if url.path.startswith(ARTIFACTS):
                    data = fake.artifacts.get(url.path[len(ARTIFACTS) :])
                    return self._send(200, data) if data is not None else self._send(404, {})
                q = {k: v[0] for k, v in parse_qs(url.query).items()}
                code, body = fake.get(url.path[len(API) :], q)
                self._send(code, body)

            def do_POST(self):
                code, body = fake.post(
                    urlparse(self.path).path[len(API) :], json.loads(self._body() or b"{}")
                )
                self._send(code, body)

            def do_PUT(self):
                fake.artifacts[urlparse(self.path).path[len(ARTIFACTS) :]] = self._body()
                self._send(200, {})

        return Handler

    @staticmethod
    def _error(code: str, message: str, status: int = 400):
        return status, {"error_code": code, "message": message}

    def get(self, endpoint: str, q: dict):
        if endpoint == "experiments/get-by-name":
            if q["experiment_name"] not in self.experiments:
                return self._error("RESOURCE_DOES_NOT_EXIST", "no such experiment", 404)
            return 200, {"experiment": {"experiment_id": self.experiments[q["experiment_name"]]}}
        if endpoint == "model-versions/get":
            return 200, {"model_version": self.models[q["name"]]["versions"][q["version"]]}
        if endpoint == "registered-models/alias":
            version = self.models.get(q["name"], {}).get("aliases", {}).get(q["alias"])
            if version is None:
                return self._error(
                    "INVALID_PARAMETER_VALUE", f"Registered model alias {q['alias']} not found."
                )
            return 200, {"model_version": self.models[q["name"]]["versions"][version]}
        return 404, {}

    def post(self, endpoint: str, body: dict):
        if endpoint == "experiments/create":
            self.experiments[body["name"]] = str(len(self.experiments) + 1)
            return 200, {"experiment_id": self.experiments[body["name"]]}
        if endpoint == "runs/create":
            run_id = f"run{len(self.runs) + 1}"
            uri = f"mlflow-artifacts:/{body['experiment_id']}/{run_id}/artifacts"
            self.runs[run_id] = {
                "experiment_id": body["experiment_id"],
                "artifact_uri": uri,
                "status": "RUNNING",
                "tags": {t["key"]: t["value"] for t in body["tags"]},
                "metrics": {},
                "params": {},
            }
            return 200, {"run": {"info": {"run_id": run_id, "artifact_uri": uri}}}
        if endpoint == "runs/log-batch":
            run = self.runs[body["run_id"]]
            run["metrics"].update({m["key"]: m["value"] for m in body["metrics"]})
            run["params"].update({p["key"]: p["value"] for p in body["params"]})
            return 200, {}
        if endpoint == "runs/set-tag":
            self.runs[body["run_id"]]["tags"][body["key"]] = body["value"]
            return 200, {}
        if endpoint == "runs/search":
            # Supports the filters housing.fresh_data uses: tags.<k> = '<v>' and status.
            clauses = [c.strip() for c in body.get("filter", "").split(" and ") if c.strip()]

            def matches(run):
                for clause in clauses:
                    key, value = (part.strip().strip("'") for part in clause.split("=", 1))
                    actual = run["status"] if key == "attributes.status" else run["tags"].get(key[5:])
                    if actual != value:
                        return False
                return run["experiment_id"] in body["experiment_ids"]

            return 200, {
                "runs": [
                    {
                        "info": {"run_id": rid, "artifact_uri": r["artifact_uri"], "status": r["status"]},
                        "data": {"tags": [{"key": k, "value": v} for k, v in r["tags"].items()]},
                    }
                    for rid, r in self.runs.items()
                    if matches(r)
                ]
            }
        if endpoint == "runs/update":
            self.runs[body["run_id"]]["status"] = body["status"]
            return 200, {}
        if endpoint == "registered-models/create":
            if body["name"] in self.models:
                return self._error("RESOURCE_ALREADY_EXISTS", "exists")
            self.models[body["name"]] = {"versions": {}, "aliases": {}}
            return 200, {}
        if endpoint == "model-versions/create":
            model = self.models[body["name"]]
            version = str(len(model["versions"]) + 1)
            model["versions"][version] = {
                "name": body["name"],
                "version": version,
                "source": body["source"],
                "tags": body.get("tags", []),
            }
            return 200, {"model_version": model["versions"][version]}
        if endpoint == "registered-models/alias":
            self.models[body["name"]]["aliases"][body["alias"]] = body["version"]
            return 200, {}
        return 404, {}
