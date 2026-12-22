"""Retraining: fetch data, train, gate, log to MLflow, register a candidate.

Runs as a Kubernetes CronJob from the same signed image that serves traffic, so the
code that trains a model is the code that will load it. It runs weekly, on demand
(`make retrain`), and when the input-drift alert fires (housing.trigger).

Training data is the public base dataset plus every fresh labelled batch stored in MLflow
(housing.fresh_data), so a retrain after drift learns from the shifted market.

    python -m housing.retrain

A version that passes the R2 gate and scores at least as well as the current champion
gets the `candidate` alias. Nothing reaches prod from here: promotion is a Git commit
that pins the version and its SHA-256 in the prod overlay (`make promote-model`),
which Argo CD syncs and Argo Rollouts releases as a canary.
"""

from __future__ import annotations

import hashlib
import logging
import os
import sys
import tempfile
import urllib.request
from pathlib import Path

import sklearn

from housing import __version__
from housing.config import settings
from housing.data import EXPECTED_ROWS
from housing.fresh_data import combine, fetch_batches
from housing.registry import MlflowClient, RegistryError, sha256_file
from housing.telemetry import configure_logging
from housing.train import HYPERPARAMS, train

log = logging.getLogger("housing.retrain")

MODEL_NAME = os.getenv("MODEL_NAME", "housing-price")
EXPERIMENT = os.getenv("MLFLOW_EXPERIMENT", "housing-price")
DATA_URL = os.getenv(
    "DATA_URL", "https://raw.githubusercontent.com/ageron/handson-ml2/master/datasets/housing/housing.csv"
)
# Empty means "accept whatever DATA_URL serves" (a live feed). Pinned for the public dataset.
DATA_SHA256 = os.getenv("DATA_SHA256", "8a3727f4cf54ac1a327f69b1d5b4db54c5834ea81c6e4efc0d163300022a685e")
# Why this run happened: what the alert trigger set, `make retrain`, or the weekly schedule.
REASON = os.getenv("RETRAIN_REASON") or (
    "manual" if os.getenv("JOB_NAME", "").startswith("retrain-manual-") else "schedule"
)


def fetch(url: str, expected_sha256: str, dest: Path) -> Path:
    dest.parent.mkdir(parents=True, exist_ok=True)
    with urllib.request.urlopen(url, timeout=60) as resp:  # noqa: S310 (https URL from config)
        dest.write_bytes(resp.read())
    digest = hashlib.sha256(dest.read_bytes()).hexdigest()
    if expected_sha256 and digest != expected_sha256:
        raise ValueError(f"dataset checksum mismatch: got {digest}, want {expected_sha256}")
    return dest


def main() -> int:
    configure_logging(settings.log_level)
    tracking_uri = os.environ["MLFLOW_TRACKING_URI"]
    client = MlflowClient(tracking_uri)
    work = Path(tempfile.mkdtemp(prefix="retrain-"))

    base = fetch(DATA_URL, DATA_SHA256, work / "housing.csv")
    batches = fetch_batches(client, work / "batches")
    rows_fresh = sum(b.rows for b in batches)
    data = combine(base, batches, work / "training.csv")
    log.info(
        "training data ready",
        extra={"fields": {"reason": REASON, "fresh_batches": len(batches), "rows_fresh": rows_fresh}},
    )
    meta = train(data, work / "model", settings.min_r2, expected_rows=EXPECTED_ROWS + rows_fresh)
    metrics, gate = meta["metrics"], meta["quality_gate"]
    model_sha = sha256_file(work / "model" / "model.joblib")

    exp = client.experiment_id(EXPERIMENT)
    run_id, artifact_uri = client.create_run(
        exp,
        f"retrain-{meta['trained_at']}",
        {
            "data_sha256": meta["data_sha256"],
            "code_version": __version__,
            "sklearn_version": sklearn.__version__,
            "trigger": REASON,
            # Lineage: exactly which labelled batches this model learned from.
            "data_batches": ",".join(b.run_id for b in batches) or "none",
        },
    )
    client.log_batch(
        run_id,
        metrics,
        {
            **HYPERPARAMS,
            "min_r2": gate["min_r2"],
            "rows_train": meta["rows_train"],
            "fresh_batches": len(batches),
            "rows_fresh": rows_fresh,
        },
    )
    for name in ("model.joblib", "metadata.json"):
        client.upload(f"{artifact_uri}/model", work / "model" / name)
    client.set_run_tag(run_id, "quality_gate", "passed" if gate["passed"] else "failed")

    if not gate["passed"]:
        client.finish_run(run_id, "FAILED")
        log.error("quality gate failed", extra={"fields": {"r2": metrics["r2"], "min_r2": gate["min_r2"]}})
        return 1
    client.finish_run(run_id)

    client.ensure_registered_model(MODEL_NAME, "California house-price regressor")
    version = client.create_version(
        MODEL_NAME,
        f"{artifact_uri}/model",
        run_id,
        {"model_sha256": model_sha, "r2": metrics["r2"], "sklearn_version": sklearn.__version__},
    )

    champion = client.get_alias(MODEL_NAME, "champion")
    champion_r2 = float(champion.tags.get("r2", "-inf")) if champion else float("-inf")
    fields = {
        "version": version,
        "r2": metrics["r2"],
        "champion_r2": champion_r2,
        "model_sha256": model_sha,
        "trigger": REASON,
        "fresh_batches": len(batches),
    }
    if metrics["r2"] >= champion_r2:
        client.set_alias(MODEL_NAME, "candidate", version)
        log.info("registered candidate; promote with `make promote-model`", extra={"fields": fields})
    else:
        log.warning("registered, but scores below the champion; not a candidate", extra={"fields": fields})
    return 0


if __name__ == "__main__":
    try:
        sys.exit(main())
    except (RegistryError, ValueError, OSError) as e:
        log.error("retraining failed: %s", e)
        sys.exit(1)
