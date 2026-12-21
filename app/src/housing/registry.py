"""Minimal MLflow tracking and model-registry client over the REST API.

Standard library only, so the serving image gains no dependencies (and no new CVEs)
for the few calls it needs: log a training run, register a model version, move an
alias, and download a version's files. Works with `mlflow server --serve-artifacts`.
"""

from __future__ import annotations

import base64
import hashlib
import json
import os
import time
import urllib.error
import urllib.parse
import urllib.request
from dataclasses import dataclass
from pathlib import Path

ARTIFACT_SCHEME = "mlflow-artifacts:/"


class RegistryError(RuntimeError):
    """An MLflow call failed or returned something unexpected."""


@dataclass(frozen=True)
class ModelVersion:
    name: str
    version: str
    source: str
    tags: dict[str, str]


def sha256_file(path: Path) -> str:
    return hashlib.sha256(path.read_bytes()).hexdigest()


class MlflowClient:
    def __init__(self, base_url: str, timeout: float = 30.0):
        self.base = base_url.rstrip("/")
        self.timeout = timeout
        # Same variables the official MLflow client reads. Needed only from outside the
        # cluster, where the Gateway puts basic auth in front of the UI and API.
        user = os.getenv("MLFLOW_TRACKING_USERNAME", "")
        password = os.getenv("MLFLOW_TRACKING_PASSWORD", "")
        self.auth = "Basic " + base64.b64encode(f"{user}:{password}".encode()).decode() if user else ""

    # ---------- transport ----------
    def _request(self, method: str, path: str, *, params=None, body=None, data: bytes | None = None):
        url = f"{self.base}{path}"
        if params:
            url += "?" + urllib.parse.urlencode(params)
        headers = {"authorization": self.auth} if self.auth else {}
        if body is not None:
            data = json.dumps(body).encode()
            headers["content-type"] = "application/json"
        req = urllib.request.Request(url, data=data, method=method, headers=headers)  # noqa: S310
        try:
            with urllib.request.urlopen(req, timeout=self.timeout) as resp:  # noqa: S310
                return resp.read()
        except urllib.error.HTTPError as e:
            detail = e.read().decode(errors="replace")[:500]
            raise RegistryError(f"{method} {path} -> {e.code}: {detail}") from e
        except OSError as e:
            raise RegistryError(f"{method} {path} failed: {e}") from e

    def _api(self, method: str, endpoint: str, **kw) -> dict:
        raw = self._request(method, f"/api/2.0/mlflow/{endpoint}", **kw)
        return json.loads(raw) if raw else {}

    # ---------- tracking ----------
    def experiment_id(self, name: str) -> str:
        try:
            return self._api("GET", "experiments/get-by-name", params={"experiment_name": name})[
                "experiment"
            ]["experiment_id"]
        except RegistryError as e:
            if "RESOURCE_DOES_NOT_EXIST" not in str(e):
                raise
        return self._api("POST", "experiments/create", body={"name": name})["experiment_id"]

    def create_run(self, experiment_id: str, run_name: str, tags: dict[str, str]) -> tuple[str, str]:
        run = self._api(
            "POST",
            "runs/create",
            body={
                "experiment_id": experiment_id,
                "run_name": run_name,
                "start_time": int(time.time() * 1000),
                "tags": [{"key": k, "value": str(v)} for k, v in tags.items()],
            },
        )["run"]["info"]
        return run["run_id"], run["artifact_uri"]

    def log_batch(self, run_id: str, metrics: dict[str, float], params: dict[str, str]) -> None:
        now = int(time.time() * 1000)
        self._api(
            "POST",
            "runs/log-batch",
            body={
                "run_id": run_id,
                "metrics": [
                    {"key": k, "value": float(v), "timestamp": now, "step": 0} for k, v in metrics.items()
                ],
                "params": [{"key": k, "value": str(v)} for k, v in params.items()],
            },
        )

    def set_run_tag(self, run_id: str, key: str, value: str) -> None:
        self._api("POST", "runs/set-tag", body={"run_id": run_id, "key": key, "value": value})

    def search_runs(self, experiment_id: str, filter_string: str = "") -> list[dict]:
        """Runs matching an MLflow filter, oldest first: [{run_id, artifact_uri, status, tags}]."""
        runs, token = [], None
        while True:
            body = {
                "experiment_ids": [experiment_id],
                "filter": filter_string,
                "max_results": 1000,
                "order_by": ["attributes.start_time ASC"],
            }
            if token:
                body["page_token"] = token
            page = self._api("POST", "runs/search", body=body)
            for run in page.get("runs", []):
                info = run["info"]
                runs.append(
                    {
                        "run_id": info["run_id"],
                        "artifact_uri": info["artifact_uri"],
                        "status": info.get("status", ""),
                        "tags": {t["key"]: t["value"] for t in run.get("data", {}).get("tags", [])},
                    }
                )
            token = page.get("next_page_token")
            if not token:
                return runs

    def finish_run(self, run_id: str, status: str = "FINISHED") -> None:
        self._api(
            "POST",
            "runs/update",
            body={"run_id": run_id, "status": status, "end_time": int(time.time() * 1000)},
        )

    # ---------- artifacts ----------
    @staticmethod
    def _artifact_path(uri: str) -> str:
        if not uri.startswith(ARTIFACT_SCHEME):
            raise RegistryError(f"unsupported artifact URI {uri!r}: run the server with --serve-artifacts")
        return uri[len(ARTIFACT_SCHEME) :].strip("/")

    def upload(self, artifact_uri: str, local: Path) -> None:
        path = f"{self._artifact_path(artifact_uri)}/{local.name}"
        self._request(
            "PUT", f"/api/2.0/mlflow-artifacts/artifacts/{urllib.parse.quote(path)}", data=local.read_bytes()
        )

    def download(self, artifact_uri: str, name: str, dest: Path) -> Path:
        path = f"{self._artifact_path(artifact_uri)}/{name}"
        dest.mkdir(parents=True, exist_ok=True)
        out = dest / name
        out.write_bytes(
            self._request("GET", f"/api/2.0/mlflow-artifacts/artifacts/{urllib.parse.quote(path)}")
        )
        return out

    # ---------- registry ----------
    def ensure_registered_model(self, name: str, description: str = "") -> None:
        try:
            self._api("POST", "registered-models/create", body={"name": name, "description": description})
        except RegistryError as e:
            if "RESOURCE_ALREADY_EXISTS" not in str(e):
                raise

    def create_version(self, name: str, source: str, run_id: str, tags: dict[str, str]) -> str:
        mv = self._api(
            "POST",
            "model-versions/create",
            body={
                "name": name,
                "source": source,
                "run_id": run_id,
                "tags": [{"key": k, "value": str(v)} for k, v in tags.items()],
            },
        )["model_version"]
        return mv["version"]

    def set_alias(self, name: str, alias: str, version: str) -> None:
        self._api("POST", "registered-models/alias", body={"name": name, "alias": alias, "version": version})

    def _version(self, mv: dict) -> ModelVersion:
        return ModelVersion(
            name=mv["name"],
            version=mv["version"],
            source=mv["source"],
            tags={t["key"]: t["value"] for t in mv.get("tags", [])},
        )

    def get_version(self, name: str, version: str) -> ModelVersion:
        return self._version(
            self._api("GET", "model-versions/get", params={"name": name, "version": version})["model_version"]
        )

    def get_alias(self, name: str, alias: str) -> ModelVersion | None:
        try:
            mv = self._api("GET", "registered-models/alias", params={"name": name, "alias": alias})
        except RegistryError as e:
            # MLflow 3 answers a missing alias with 400 INVALID_PARAMETER_VALUE "... not found".
            if "RESOURCE_DOES_NOT_EXIST" in str(e) or "not found" in str(e):
                return None
            raise
        return self._version(mv["model_version"])
