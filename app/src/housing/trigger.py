"""Retrain on alert: Alertmanager calls this webhook, which starts the retraining Job.

    python -m housing.trigger          # in-cluster, as the retrain-trigger Deployment

The input-drift alert (HousingInputDrift) is routed here by Alertmanager. For a firing
alert on the allow-list, the service creates a Job from the `housing-retrain` CronJob's
template, the same way `kubectl create job --from=cronjob/...` does, tagged with the
alert as its reason. Retraining then learns from the fresh labelled batches in MLflow.

Guard rails, so an alert that keeps firing cannot start a retraining storm:
  - only alerts named in TRIGGER_ALERTS, and only while firing (resolved is ignored)
  - nothing while any retraining Job is still running
  - at most one alert-started retrain per COOLDOWN_SECONDS (default 6 hours)

Nothing reaches prod from here: retraining registers a candidate, and promotion stays a
reviewed Git commit (`make promote-model`), released as a canary.

Standard library and prometheus-client only, like the rest of the serving image. It
talks to the Kubernetes API with its ServiceAccount token, which RBAC limits to reading
that one CronJob and listing and creating Jobs in its namespace.
"""

from __future__ import annotations

import calendar
import json
import logging
import os
import ssl
import time
import urllib.error
import urllib.request
from collections.abc import Callable
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer

from prometheus_client import CONTENT_TYPE_LATEST, Counter, generate_latest

from housing.config import settings
from housing.telemetry import configure_logging

log = logging.getLogger("housing.trigger")

SA_DIR = "/var/run/secrets/kubernetes.io/serviceaccount"
JOB_LABEL = "homelab.dev/retrain-trigger"

TRIGGERS = Counter(
    "retrain_triggers_total",
    "Alert webhook calls, by what the trigger did with them",
    ["action"],
)

KubeCall = Callable[[str, str, dict | None], dict]


class KubeError(RuntimeError):
    """A Kubernetes API call failed."""


def in_cluster_kube() -> KubeCall:
    """A minimal Kubernetes API client using the pod's ServiceAccount."""
    host = os.environ["KUBERNETES_SERVICE_HOST"]
    port = os.environ.get("KUBERNETES_SERVICE_PORT", "443")
    ctx = ssl.create_default_context(cafile=f"{SA_DIR}/ca.crt")

    def call(method: str, path: str, body: dict | None = None) -> dict:
        # Read the token on every call: Kubernetes rotates projected tokens.
        with open(f"{SA_DIR}/token") as f:
            token = f.read().strip()
        req = urllib.request.Request(  # noqa: S310 (in-cluster API server URL)
            f"https://{host}:{port}{path}",
            data=json.dumps(body).encode() if body is not None else None,
            method=method,
            headers={"authorization": f"Bearer {token}", "content-type": "application/json"},
        )
        try:
            with urllib.request.urlopen(req, context=ctx, timeout=15) as resp:  # noqa: S310
                return json.loads(resp.read() or b"{}")
        except urllib.error.HTTPError as e:
            raise KubeError(f"{method} {path} -> {e.code}: {e.read().decode(errors='replace')[:300]}") from e
        except OSError as e:
            raise KubeError(f"{method} {path} failed: {e}") from e

    return call


class Trigger:
    def __init__(
        self,
        kube: KubeCall,
        namespace: str,
        cronjob: str,
        alerts: set[str],
        cooldown_seconds: int,
        now: Callable[[], float] = time.time,
    ):
        self.kube = kube
        self.namespace = namespace
        self.cronjob = cronjob
        self.alerts = alerts
        self.cooldown = cooldown_seconds
        self.now = now

    def handle(self, payload: dict) -> dict:
        """Decide what an Alertmanager webhook payload should do, and do it."""
        firing = [
            a
            for a in payload.get("alerts", [])
            if a.get("status") == "firing" and a.get("labels", {}).get("alertname") in self.alerts
        ]
        if not firing:
            return {"action": "ignored", "reason": "no firing alert on the allow-list"}

        jobs = self.kube("GET", f"/apis/batch/v1/namespaces/{self.namespace}/jobs", None)["items"]
        retrains = [j for j in jobs if self._is_retrain(j)]
        running = [j["metadata"]["name"] for j in retrains if self._is_running(j)]
        if running:
            return {"action": "busy", "reason": f"retraining already running: {', '.join(running)}"}
        recent = [
            j
            for j in retrains
            if j["metadata"].get("labels", {}).get(JOB_LABEL) == "alert"
            and self.now() - self._created(j) < self.cooldown
        ]
        if recent:
            name = recent[-1]["metadata"]["name"]
            return {"action": "cooldown", "reason": f"{name} ran less than {self.cooldown}s ago"}

        alert = firing[0]["labels"]["alertname"]
        job = self._job_from_cronjob(reason=f"alert:{alert}")
        created = self.kube("POST", f"/apis/batch/v1/namespaces/{self.namespace}/jobs", job)
        return {"action": "started", "job": created["metadata"]["name"], "alert": alert}

    def _job_from_cronjob(self, reason: str) -> dict:
        cj = self.kube("GET", f"/apis/batch/v1/namespaces/{self.namespace}/cronjobs/{self.cronjob}", None)
        template = cj["spec"]["jobTemplate"]
        spec = json.loads(json.dumps(template["spec"]))
        for container in spec["template"]["spec"]["containers"]:
            env = [e for e in container.get("env", []) if e["name"] != "RETRAIN_REASON"]
            container["env"] = env + [{"name": "RETRAIN_REASON", "value": reason}]
        labels = {**template.get("metadata", {}).get("labels", {}), JOB_LABEL: "alert"}
        return {
            "apiVersion": "batch/v1",
            "kind": "Job",
            "metadata": {
                "name": f"{self.cronjob}-alert-{int(self.now())}",
                "namespace": self.namespace,
                "labels": labels,
                "annotations": {"homelab.dev/retrain-reason": reason},
                # Owned by the CronJob, like `kubectl create job --from`, so it shows up and
                # is cleaned up with it.
                "ownerReferences": [
                    {
                        "apiVersion": "batch/v1",
                        "kind": "CronJob",
                        "name": cj["metadata"]["name"],
                        "uid": cj["metadata"]["uid"],
                    }
                ],
            },
            "spec": spec,
        }

    def _is_retrain(self, job: dict) -> bool:
        owners = job["metadata"].get("ownerReferences", [])
        return any(o.get("kind") == "CronJob" and o.get("name") == self.cronjob for o in owners)

    @staticmethod
    def _is_running(job: dict) -> bool:
        conditions = job.get("status", {}).get("conditions", [])
        finished = any(c["type"] in ("Complete", "Failed") and c["status"] == "True" for c in conditions)
        return not finished

    @staticmethod
    def _created(job: dict) -> float:
        return calendar.timegm(time.strptime(job["metadata"]["creationTimestamp"], "%Y-%m-%dT%H:%M:%SZ"))


def make_handler(trigger: Trigger):
    class Handler(BaseHTTPRequestHandler):
        def log_message(self, *args):  # requests are logged as JSON below instead
            pass

        def _send(self, code: int, body: bytes, content_type: str = "application/json"):
            self.send_response(code)
            self.send_header("content-type", content_type)
            self.send_header("content-length", str(len(body)))
            self.end_headers()
            self.wfile.write(body)

        def do_GET(self):
            if self.path == "/healthz":
                return self._send(200, b'{"status":"ok"}')
            if self.path == "/metrics":
                return self._send(200, generate_latest(), CONTENT_TYPE_LATEST)
            self._send(404, b"{}")

        def do_POST(self):
            if self.path != "/alerts":
                return self._send(404, b"{}")
            try:
                length = int(self.headers.get("content-length", 0))
                if length > 1_000_000:
                    return self._send(413, b'{"error":"payload too large"}')
                result = trigger.handle(json.loads(self.rfile.read(length) or b"{}"))
            except (ValueError, KeyError) as e:
                TRIGGERS.labels("invalid").inc()
                return self._send(400, json.dumps({"error": f"bad payload: {e}"}).encode())
            except KubeError as e:
                TRIGGERS.labels("error").inc()
                log.error("could not start retraining: %s", e)
                # 5xx makes Alertmanager retry the notification.
                return self._send(502, json.dumps({"error": str(e)}).encode())
            TRIGGERS.labels(result["action"]).inc()
            log.info("alert webhook handled", extra={"fields": result})
            self._send(202 if result["action"] == "started" else 200, json.dumps(result).encode())

    return Handler


def main() -> None:
    configure_logging(settings.log_level)
    trigger = Trigger(
        kube=in_cluster_kube(),
        namespace=os.getenv("POD_NAMESPACE", "mlops"),
        cronjob=os.getenv("RETRAIN_CRONJOB", "housing-retrain"),
        alerts={a.strip() for a in os.getenv("TRIGGER_ALERTS", "HousingInputDrift").split(",") if a.strip()},
        cooldown_seconds=int(os.getenv("COOLDOWN_SECONDS", "21600")),
    )
    port = int(os.getenv("PORT", "8080"))
    log.info("retrain trigger listening", extra={"fields": {"port": port, "alerts": sorted(trigger.alerts)}})
    ThreadingHTTPServer(("0.0.0.0", port), make_handler(trigger)).serve_forever()  # noqa: S104


if __name__ == "__main__":
    main()
