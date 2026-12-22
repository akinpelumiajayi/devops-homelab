"""Publish a batch of fresh labelled data (inputs plus the observed sale price) to MLflow.

    python scripts/add_labelled_data.py sales-2026-12.csv --source crm-export
    make add-data FILE=sales-2026-12.csv

The CSV needs the dataset's feature columns and median_house_value. It is validated
against the dataset schema, stored as a run in the `housing-labelled-data` experiment
with its row count and SHA-256, and used by every retraining from then on (scheduled,
manual, or started by the input-drift alert).

Talks to MLflow through the Gateway (https://mlflow.localtest.me) unless
MLFLOW_TRACKING_URI says otherwise; MLFLOW_TRACKING_USERNAME/PASSWORD are sent when set.
"""

from __future__ import annotations

import argparse
import os
import sys
from pathlib import Path

ROOT = Path(__file__).resolve().parents[1]
sys.path.insert(0, str(ROOT / "app" / "src"))

from housing.data import DataValidationError  # noqa: E402
from housing.fresh_data import add_batch  # noqa: E402
from housing.registry import MlflowClient, RegistryError  # noqa: E402


def mlflow_client() -> MlflowClient:
    port = os.getenv("TF_VAR_https_port", "443")
    default_uri = "https://mlflow.localtest.me" + ("" if port == "443" else f":{port}")
    return MlflowClient(os.getenv("MLFLOW_TRACKING_URI", default_uri))


def main() -> int:
    parser = argparse.ArgumentParser(
        description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter
    )
    parser.add_argument("file", type=Path, help="labelled CSV")
    parser.add_argument("--source", default="manual", help="where the batch came from, recorded on the run")
    args = parser.parse_args()
    try:
        batch = add_batch(mlflow_client(), args.file, args.source)
    except (DataValidationError, RegistryError, OSError) as e:
        print(f"not added: {e}", file=sys.stderr)
        return 1
    print(f"added {batch.rows} labelled rows as MLflow run {batch.run_id} (sha256 {batch.sha256[:12]})")
    print("Every retraining now trains on them: make retrain, the weekly schedule, or a drift alert.")
    return 0


if __name__ == "__main__":
    sys.exit(main())
