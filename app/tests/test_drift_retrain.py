"""Fresh labelled data and the alert-driven retraining trigger."""

from __future__ import annotations

import json
import threading
import time
import urllib.error
import urllib.request
from http.server import ThreadingHTTPServer

import pandas as pd
import pytest

from fake_mlflow import FakeMlflow
from housing import fresh_data, retrain
from housing.data import EXPECTED_ROWS, DataValidationError
from housing.registry import MlflowClient, RegistryError
from housing.trigger import JOB_LABEL, Trigger, make_handler


def shifted_batch(data_path, tmp_path, rows=300):
    """A labelled batch from a richer market: incomes and prices both up."""
    df = pd.read_csv(data_path).sample(rows, random_state=1)
    df["median_income"] = (df["median_income"] * 1.5).clip(upper=15)
    df["median_house_value"] = (df["median_house_value"] * 1.3).clip(upper=500_001)
    out = tmp_path / "sales.csv"
    df.to_csv(out, index=False)
    return out


# ---------- fresh labelled data ----------


def test_batch_round_trip(data_path, tmp_path):
    with FakeMlflow() as fake:
        client = MlflowClient(fake.url)
        added = fresh_data.add_batch(client, shifted_batch(data_path, tmp_path), source="test")
        assert added.rows == 300
        got = fresh_data.fetch_batches(client, tmp_path / "dl")
        assert [(b.run_id, b.rows, b.sha256) for b in got] == [(added.run_id, 300, added.sha256)]


def test_batch_with_a_missing_column_is_refused(data_path, tmp_path):
    bad = tmp_path / "bad.csv"
    pd.read_csv(data_path).head(10).drop(columns=["median_income"]).to_csv(bad, index=False)
    with FakeMlflow() as fake, pytest.raises(DataValidationError, match="missing columns"):
        fresh_data.add_batch(MlflowClient(fake.url), bad, source="test")


def test_tampered_batch_is_refused(data_path, tmp_path):
    with FakeMlflow() as fake:
        client = MlflowClient(fake.url)
        fresh_data.add_batch(client, shifted_batch(data_path, tmp_path), source="test")
        key = next(k for k in fake.artifacts if k.endswith("/data/batch.csv"))
        fake.artifacts[key] += b"-122.0,37.0,10,100,20,50,20,3.0,INLAND,100000\n"
        with pytest.raises(RegistryError, match="does not match its recorded sha256"):
            fresh_data.fetch_batches(client, tmp_path / "dl")


def test_retrain_learns_from_fresh_batches(monkeypatch, data_path, tmp_path):
    with FakeMlflow() as fake:
        client = MlflowClient(fake.url)
        fresh_data.add_batch(client, shifted_batch(data_path, tmp_path), source="test")
        monkeypatch.setenv("MLFLOW_TRACKING_URI", fake.url)
        monkeypatch.setattr(retrain, "DATA_URL", data_path.as_uri())
        monkeypatch.setattr(retrain, "REASON", "alert:HousingInputDrift")

        assert retrain.main() == 0
        run = next(r for r in fake.runs.values() if r["tags"].get("trigger"))
        assert run["tags"]["trigger"] == "alert:HousingInputDrift"
        assert run["params"]["fresh_batches"] == "1"
        assert run["params"]["rows_fresh"] == "300"
        batch_run = next(rid for rid, r in fake.runs.items() if r["tags"].get("kind") == "labelled-batch")
        assert run["tags"]["data_batches"] == batch_run
        # 80% of base plus batch rows went into training.
        assert int(run["params"]["rows_train"]) == int((EXPECTED_ROWS + 300) * 0.8)


# ---------- alert trigger ----------

CRONJOB = {
    "metadata": {"name": "housing-retrain", "uid": "cj-uid"},
    "spec": {
        "jobTemplate": {
            "metadata": {"labels": {"app.kubernetes.io/component": "retrain"}},
            "spec": {
                "template": {
                    "spec": {
                        "containers": [
                            {"name": "retrain", "env": [{"name": "RETRAIN_REASON", "value": "schedule"}]}
                        ]
                    }
                }
            },
        }
    },
}


class FakeKube:
    def __init__(self, jobs=None):
        self.jobs = jobs or []
        self.created = []

    def __call__(self, method, path, body):
        if method == "GET" and path.endswith("/jobs"):
            return {"items": self.jobs}
        if method == "GET" and path.endswith("/cronjobs/housing-retrain"):
            return CRONJOB
        if method == "POST" and path.endswith("/jobs"):
            self.created.append(body)
            return body
        raise AssertionError(f"unexpected call {method} {path}")


def job(name, created, finished=True, alert=True):
    labels = {JOB_LABEL: "alert"} if alert else {}
    return {
        "metadata": {
            "name": name,
            "labels": labels,
            "creationTimestamp": created,
            "ownerReferences": [{"kind": "CronJob", "name": "housing-retrain"}],
        },
        "status": {"conditions": [{"type": "Complete", "status": "True"}] if finished else []},
    }


NOW = 1_800_000_000.0


def stamp(seconds_before_now: float) -> str:
    return time.strftime("%Y-%m-%dT%H:%M:%SZ", time.gmtime(NOW - seconds_before_now))


def alert(name="HousingInputDrift", status="firing"):
    return {"alerts": [{"status": status, "labels": {"alertname": name}}]}


def make_trigger(kube, now=NOW):
    return Trigger(kube, "mlops", "housing-retrain", {"HousingInputDrift"}, 6 * 3600, now=lambda: now)


def test_firing_drift_alert_starts_a_retrain():
    kube = FakeKube()
    result = make_trigger(kube).handle(alert())
    assert result["action"] == "started"
    created = kube.created[0]
    assert created["metadata"]["labels"][JOB_LABEL] == "alert"
    assert created["metadata"]["labels"]["app.kubernetes.io/component"] == "retrain"
    assert created["metadata"]["ownerReferences"][0]["uid"] == "cj-uid"
    env = created["spec"]["template"]["spec"]["containers"][0]["env"]
    assert env == [{"name": "RETRAIN_REASON", "value": "alert:HousingInputDrift"}]


@pytest.mark.parametrize("payload", [alert(status="resolved"), alert(name="HousingApiDown"), {}])
def test_other_alerts_are_ignored(payload):
    kube = FakeKube()
    assert make_trigger(kube).handle(payload)["action"] == "ignored"
    assert kube.created == []


def test_no_second_retrain_while_one_runs():
    kube = FakeKube([job("housing-retrain-29999", stamp(60), finished=False, alert=False)])
    assert make_trigger(kube).handle(alert())["action"] == "busy"
    assert kube.created == []


def test_cooldown_after_an_alert_started_retrain():
    kube = FakeKube([job("housing-retrain-alert-1", stamp(2 * 3600))])
    assert make_trigger(kube).handle(alert())["action"] == "cooldown"
    # Five hours on, the alert-started retrain is 7 hours old: past the 6-hour cooldown.
    assert make_trigger(kube, NOW + 5 * 3600).handle(alert())["action"] == "started"


def test_scheduled_runs_do_not_count_towards_the_cooldown():
    kube = FakeKube([job("housing-retrain-29999", stamp(60), alert=False)])
    assert make_trigger(kube).handle(alert())["action"] == "started"


def test_webhook_http_contract():
    kube = FakeKube()
    server = ThreadingHTTPServer(("127.0.0.1", 0), make_handler(make_trigger(kube)))
    threading.Thread(target=server.serve_forever, daemon=True).start()
    base = f"http://127.0.0.1:{server.server_port}"
    try:

        def post(body):
            req = urllib.request.Request(f"{base}/alerts", data=body, method="POST")  # noqa: S310
            try:
                with urllib.request.urlopen(req) as r:  # noqa: S310
                    return r.status, json.loads(r.read())
            except urllib.error.HTTPError as e:
                return e.code, json.loads(e.read())

        status, body = post(json.dumps(alert()).encode())
        assert (status, body["action"]) == (202, "started")
        status, _ = post(b"not json")
        assert status == 400
        with urllib.request.urlopen(f"{base}/metrics") as r:  # noqa: S310
            assert b'retrain_triggers_total{action="started"} 1.0' in r.read()
        with urllib.request.urlopen(f"{base}/healthz") as r:  # noqa: S310
            assert r.status == 200
    finally:
        server.shutdown()
