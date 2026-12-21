"""Load and validate the California Housing dataset."""

from __future__ import annotations

from pathlib import Path

import pandas as pd

NUMERIC_FEATURES = [
    "longitude",
    "latitude",
    "housing_median_age",
    "total_rooms",
    "total_bedrooms",
    "population",
    "households",
    "median_income",
]
CATEGORICAL_FEATURES = ["ocean_proximity"]
FEATURES = NUMERIC_FEATURES + CATEGORICAL_FEATURES
TARGET = "median_house_value"
OCEAN_CATEGORIES = ["<1H OCEAN", "INLAND", "ISLAND", "NEAR BAY", "NEAR OCEAN"]
EXPECTED_ROWS = 20_640


class DataValidationError(ValueError):
    """Raised when the dataset breaks a schema or quality rule."""


def load(path: Path, expected_rows: int | None = EXPECTED_ROWS) -> pd.DataFrame:
    df = pd.read_csv(path)
    validate(df, expected_rows)
    return df


def validate(df: pd.DataFrame, expected_rows: int | None = EXPECTED_ROWS) -> None:
    """Fail fast on schema drift or bad data before training starts.

    expected_rows pins the size of the public dataset. None skips that check, for fresh
    labelled batches and the base dataset combined with them.
    """
    missing = set(FEATURES + [TARGET]) - set(df.columns)
    if missing:
        raise DataValidationError(f"missing columns: {sorted(missing)}")
    if expected_rows is not None and len(df) != expected_rows:
        raise DataValidationError(f"expected {expected_rows} rows, got {len(df)}")
    if len(df) == 0:
        raise DataValidationError("no rows")
    unknown = set(df["ocean_proximity"].unique()) - set(OCEAN_CATEGORIES)
    if unknown:
        raise DataValidationError(f"unknown ocean_proximity values: {unknown}")
    if not df["latitude"].between(32, 42).all() or not df["longitude"].between(-125, -114).all():
        raise DataValidationError("coordinates outside California")
    if (df[TARGET] <= 0).any():
        raise DataValidationError("non-positive house values")
    # total_bedrooms has 207 known nulls. Anything above 2% signals a broken file.
    null_share = df[NUMERIC_FEATURES].isna().mean().max()
    if null_share > 0.02:
        raise DataValidationError(f"null share {null_share:.2%} exceeds 2%")
