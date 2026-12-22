"""Simulate a market shift end to end: fresh labelled sales, then drifted traffic.

    make drift-demo

1. Builds a batch of labelled sales from a richer market (incomes x1.5, prices x1.3,
   capped like the source data) and publishes it to MLflow as fresh data.
2. Sends drifted traffic (incomes x1.5) to prod for --minutes, so the live median of
   median_income moves away from the training median.

The drift panel in Grafana moves within minutes. Kept up for 30 minutes, the
HousingInputDrift alert fires, Alertmanager calls the retrain trigger, and a retraining
Job learns from the fresh batch. Watch it with `kubectl -n mlops get jobs -w`, then
`make promote-model` to release the new candidate as a canary.

To exercise the trigger without waiting, send it the alert Alertmanager would send:
`make retrain-trigger-test`.
"""

from __future__ import annotations

import argparse
import subprocess
import sys
import tempfile
from pathlib import Path

import pandas as pd

ROOT = Path(__file__).resolve().parents[1]
sys.path.insert(0, str(ROOT / "app" / "src"))
sys.path.insert(0, str(Path(__file__).resolve().parent))

from add_labelled_data import mlflow_client  # noqa: E402
from housing.fresh_data import add_batch  # noqa: E402

DATA = ROOT / "data" / "raw" / "housing.csv"


def shifted_sales(rows: int, scale: float, seed: int) -> pd.DataFrame:
    df = pd.read_csv(DATA).sample(rows, random_state=seed)
    df["median_income"] = (df["median_income"] * scale).clip(upper=15)
    # Richer buyers pay more: prices follow incomes part of the way, under the source cap.
    df["median_house_value"] = (df["median_house_value"] * (1 + (scale - 1) * 0.6)).clip(upper=500_001)
    return df


def main() -> int:
    p = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    p.add_argument("--url", help="prod API base URL, e.g. https://housing.localtest.me")
    p.add_argument("--batch-only", action="store_true", help="publish the fresh batch, send no traffic")
    p.add_argument("--rows", type=int, default=2000, help="labelled rows in the fresh batch")
    p.add_argument("--scale", type=float, default=1.5, help="income shift for the batch and the traffic")
    p.add_argument("--minutes", type=float, default=35, help="how long to send drifted traffic")
    p.add_argument("--rps", type=float, default=5)
    p.add_argument("--seed", type=int, default=11)
    a = p.parse_args()
    if not (a.url or a.batch_only):
        p.error("--url is required unless --batch-only")

    with tempfile.TemporaryDirectory() as tmp:
        csv = Path(tmp) / f"drift-demo-x{a.scale}.csv"
        shifted_sales(a.rows, a.scale, a.seed).to_csv(csv, index=False)
        batch = add_batch(mlflow_client(), csv, source="drift-demo")
    print(f"1/2 fresh data: {batch.rows} labelled rows from a x{a.scale} market -> MLflow run {batch.run_id}")
    if a.batch_only:
        return 0

    requests = int(a.minutes * 60 * a.rps)
    print(f"2/2 drifted traffic: {requests} requests at {a.rps}/s for {a.minutes:g} min (Ctrl-C stops it)")
    cmd = [
        sys.executable,
        str(ROOT / "scripts" / "load_test.py"),
        "--url", a.url,
        "--requests", str(requests),
        "--batch", "10",
        "--rps", str(a.rps),
        "--workers", "4",
        "--income-scale", str(a.scale),
    ]  # fmt: skip
    return subprocess.call(cmd)  # noqa: S603 (fixed argv, no shell)


if __name__ == "__main__":
    sys.exit(main())
