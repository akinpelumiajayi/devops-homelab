"""Train the house-price model and enforce a quality gate.

Usage: python -m housing.train --data data/raw/housing.csv --out model/
Exits non-zero when test R2 falls below MIN_R2, which stops the CI pipeline.
"""

from __future__ import annotations

import argparse
import hashlib
import json
import sys
import time
from datetime import UTC, datetime
from pathlib import Path

import joblib
import numpy as np
import sklearn
from sklearn.compose import ColumnTransformer
from sklearn.ensemble import HistGradientBoostingRegressor
from sklearn.impute import SimpleImputer
from sklearn.metrics import mean_absolute_error, r2_score, root_mean_squared_error
from sklearn.model_selection import train_test_split
from sklearn.pipeline import Pipeline
from sklearn.preprocessing import OneHotEncoder

from housing import __version__
from housing.config import settings
from housing.data import (
    CATEGORICAL_FEATURES,
    EXPECTED_ROWS,
    FEATURES,
    NUMERIC_FEATURES,
    OCEAN_CATEGORIES,
    TARGET,
    load,
)

# Logged to MLflow with every retraining run, so runs can be compared on them.
HYPERPARAMS = {"max_iter": 400, "learning_rate": 0.08, "max_leaf_nodes": 48}


def build_pipeline(random_state: int) -> Pipeline:
    pre = ColumnTransformer(
        [
            ("num", SimpleImputer(strategy="median"), NUMERIC_FEATURES),
            (
                "cat",
                OneHotEncoder(categories=[OCEAN_CATEGORIES], handle_unknown="ignore"),
                CATEGORICAL_FEATURES,
            ),
        ]
    )
    model = HistGradientBoostingRegressor(**HYPERPARAMS, random_state=random_state)
    return Pipeline([("pre", pre), ("model", model)])


def feature_stats(frame) -> dict:
    """Quartiles of each numeric training feature. The API exports them as the drift baseline."""
    return {
        col: {q: round(float(frame[col].quantile(float(q))), 4) for q in ("0.25", "0.5", "0.75")}
        for col in NUMERIC_FEATURES
    }


def train(
    data_path: Path,
    out_dir: Path,
    min_r2: float,
    random_state: int = 42,
    expected_rows: int | None = EXPECTED_ROWS,
) -> dict:
    df = load(data_path, expected_rows)
    x_train, x_test, y_train, y_test = train_test_split(
        df[FEATURES], df[TARGET], test_size=0.2, random_state=random_state
    )
    pipe = build_pipeline(random_state)
    start = time.perf_counter()
    pipe.fit(x_train, y_train)
    train_seconds = time.perf_counter() - start
    pred = pipe.predict(x_test)

    metrics = {
        "r2": round(float(r2_score(y_test, pred)), 4),
        "mae": round(float(mean_absolute_error(y_test, pred)), 2),
        "rmse": round(float(root_mean_squared_error(y_test, pred)), 2),
        "baseline_mae": round(float(np.mean(np.abs(y_test - y_train.median()))), 2),
    }
    meta = {
        "model_version": __version__,
        "algorithm": "HistGradientBoostingRegressor",
        # A pickled model only loads safely in the scikit-learn minor it was trained with.
        "sklearn_version": sklearn.__version__,
        "trained_at": datetime.now(UTC).isoformat(timespec="seconds"),
        "train_seconds": round(train_seconds, 2),
        "data_sha256": hashlib.sha256(data_path.read_bytes()).hexdigest(),
        "rows_train": len(x_train),
        "rows_test": len(x_test),
        "features": FEATURES,
        "training_stats": feature_stats(x_train),
        "metrics": metrics,
        "quality_gate": {"min_r2": min_r2, "passed": metrics["r2"] >= min_r2},
    }

    out_dir.mkdir(parents=True, exist_ok=True)
    joblib.dump(pipe, out_dir / "model.joblib")
    (out_dir / "metadata.json").write_text(json.dumps(meta, indent=2))
    return meta


def main() -> int:
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--data", type=Path, default=settings.data_path)
    parser.add_argument("--out", type=Path, default=settings.model_dir)
    parser.add_argument("--min-r2", type=float, default=settings.min_r2)
    args = parser.parse_args()

    meta = train(args.data, args.out, args.min_r2)
    print(json.dumps(meta, indent=2))
    if not meta["quality_gate"]["passed"]:
        print(f"QUALITY GATE FAILED: r2={meta['metrics']['r2']} < {args.min_r2}", file=sys.stderr)
        return 1
    print("QUALITY GATE PASSED")
    return 0


if __name__ == "__main__":
    sys.exit(main())
