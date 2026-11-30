import json


def test_model_beats_quality_gate(trained_model_dir):
    meta = json.loads((trained_model_dir / "metadata.json").read_text())
    assert meta["quality_gate"]["passed"]
    assert meta["metrics"]["r2"] >= 0.75


def test_model_beats_naive_baseline_by_wide_margin(trained_model_dir):
    m = json.loads((trained_model_dir / "metadata.json").read_text())["metrics"]
    assert m["mae"] < 0.5 * m["baseline_mae"]


def test_metadata_records_data_lineage(trained_model_dir):
    meta = json.loads((trained_model_dir / "metadata.json").read_text())
    assert len(meta["data_sha256"]) == 64
    assert meta["rows_train"] + meta["rows_test"] == 20_640


def test_metadata_records_training_quartiles(trained_model_dir):
    stats = json.loads((trained_model_dir / "metadata.json").read_text())["training_stats"]
    income = stats["median_income"]
    assert income["0.25"] < income["0.5"] < income["0.75"]
    # The real training median sits near 3.5 (35,000 USD).
    assert 3.0 < income["0.5"] < 4.0
