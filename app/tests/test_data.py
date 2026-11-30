import pandas as pd
import pytest

from housing.data import EXPECTED_ROWS, DataValidationError, load, validate


def test_real_dataset_passes_validation(data_path):
    df = load(data_path)
    assert len(df) == EXPECTED_ROWS
    assert df["total_bedrooms"].isna().sum() == 207


def test_missing_column_is_rejected(data_path):
    df = pd.read_csv(data_path).drop(columns=["median_income"])
    with pytest.raises(DataValidationError, match="missing columns"):
        validate(df)


def test_unknown_category_is_rejected(data_path):
    df = pd.read_csv(data_path)
    df.loc[0, "ocean_proximity"] = "MOON"
    with pytest.raises(DataValidationError, match="ocean_proximity"):
        validate(df)


def test_coordinates_outside_california_are_rejected(data_path):
    df = pd.read_csv(data_path)
    df.loc[0, "latitude"] = 51.38  # Sheffield
    with pytest.raises(DataValidationError, match="California"):
        validate(df)
