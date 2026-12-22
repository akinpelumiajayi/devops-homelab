"""Fresh labelled data: batches of real sales, kept in MLflow, that retraining learns from.

The public dataset never changes, so a model retrained on it alone never learns that the
market moved. New labelled rows (inputs plus the sale price that was eventually observed)
arrive as CSV batches. Each batch is stored as one run in the `housing-labelled-data`
experiment, with its row count and SHA-256 as tags, so it is versioned, auditable in the
MLflow UI and covered by the nightly MLflow backup.

    add_batch(client, Path("sales-2026-12.csv"), source="crm-export")   # publish
    batches = fetch_batches(client, workdir)                            # retraining

Retraining verifies every batch against its recorded hash and the dataset schema
before it trains on the base dataset plus all batches.
"""

from __future__ import annotations

import logging
import os
import shutil
import tempfile
from dataclasses import dataclass
from pathlib import Path

import pandas as pd

from housing.data import FEATURES, TARGET, validate
from housing.registry import MlflowClient, RegistryError, sha256_file

log = logging.getLogger("housing.fresh_data")

EXPERIMENT = os.getenv("DATA_EXPERIMENT", "housing-labelled-data")
KIND = "labelled-batch"
ARTIFACT_DIR = "data"
FILE = "batch.csv"


@dataclass(frozen=True)
class Batch:
    run_id: str
    path: Path
    rows: int
    sha256: str
    source: str


def add_batch(client: MlflowClient, csv: Path, source: str) -> Batch:
    """Validate a labelled CSV and store it in MLflow as a new batch."""
    df = pd.read_csv(csv)
    validate(df, expected_rows=None)
    with tempfile.TemporaryDirectory() as tmp:
        # Stored under a fixed name, so retraining knows where to find it.
        staged = Path(tmp) / FILE
        df[FEATURES + [TARGET]].to_csv(staged, index=False)
        digest = sha256_file(staged)
        run_id, artifact_uri = client.create_run(
            client.experiment_id(EXPERIMENT),
            f"batch-{csv.stem}",
            {"kind": KIND, "rows": str(len(df)), "sha256": digest, "source": source, "file": csv.name},
        )
        client.upload(f"{artifact_uri}/{ARTIFACT_DIR}", staged)
        client.finish_run(run_id)
        return Batch(run_id, csv, len(df), digest, source)


def fetch_batches(client: MlflowClient, dest: Path) -> list[Batch]:
    """Download every finished batch, oldest first, refusing any that fails its checks."""
    runs = client.search_runs(
        client.experiment_id(EXPERIMENT), f"tags.kind = '{KIND}' and attributes.status = 'FINISHED'"
    )
    batches = []
    for run in runs:
        tags = run["tags"]
        path = client.download(f"{run['artifact_uri']}/{ARTIFACT_DIR}", FILE, dest / run["run_id"])
        if sha256_file(path) != tags.get("sha256"):
            raise RegistryError(f"batch {run['run_id']} does not match its recorded sha256")
        df = pd.read_csv(path)
        validate(df, expected_rows=int(tags["rows"]))
        batches.append(Batch(run["run_id"], path, len(df), tags["sha256"], tags.get("source", "")))
    return batches


def combine(base: Path, batches: list[Batch], out: Path) -> Path:
    """The base dataset followed by every batch, in one CSV for training."""
    if not batches:
        shutil.copyfile(base, out)
        return out
    frames = [pd.read_csv(base)] + [pd.read_csv(b.path) for b in batches]
    pd.concat(frames, ignore_index=True)[FEATURES + [TARGET]].to_csv(out, index=False)
    return out
