"""Registry client, model pinning and scheduled retraining, against an in-memory MLflow."""

from __future__ import annotations

import json
import shutil
from pathlib import Path

import pytest

from fake_mlflow import FakeMlflow
from housing import model_source, retrain
from housing.registry import MlflowClient, sha256_file

MODEL = "housing-price"


def test_registry_round_trip(tmp_path):
    with FakeMlflow() as fake:
        client = MlflowClient(fake.url)
        exp = client.experiment_id("exp")
        assert client.experiment_id("exp") == exp, "second lookup must find, not recreate"
        run_id, artifact_uri = client.create_run(exp, "run", {"data_sha256": "abc"})
        client.log_batch(run_id, {"r2": 0.8}, {"max_iter": 400})
        model = tmp_path / "model.joblib"
        model.write_bytes(b"model-bytes")
        client.upload(f"{artifact_uri}/model", model)
        client.ensure_registered_model(MODEL)
        client.ensure_registered_model(MODEL)  # idempotent
        version = client.create_version(
            MODEL, f"{artifact_uri}/model", run_id, {"model_sha256": sha256_file(model)}
        )

        assert client.get_alias(MODEL, "candidate") is None
        client.set_alias(MODEL, "candidate", version)
        pinned = client.get_alias(MODEL, "candidate")
        assert pinned.version == version
        downloaded = client.download(pinned.source, "model.joblib", tmp_path / "dl")
        assert sha256_file(downloaded) == pinned.tags["model_sha256"]


@pytest.fixture
def registry(trained_model_dir, tmp_path, monkeypatch):
    """A fake registry holding the session's trained model as version 1."""
    with FakeMlflow() as fake:
        client = MlflowClient(fake.url)
        run_id, artifact_uri = client.create_run(client.experiment_id("exp"), "run", {})
        for name in model_source.FILES:
            client.upload(f"{artifact_uri}/model", trained_model_dir / name)
        client.ensure_registered_model(MODEL)
        client.create_version(MODEL, f"{artifact_uri}/model", run_id, {})
        monkeypatch.setenv("MLFLOW_TRACKING_URI", fake.url)
        monkeypatch.setenv("MODEL_CACHE_DIR", str(tmp_path / "cache"))
        monkeypatch.setenv("MODEL_URI", f"models:/{MODEL}/1")
        monkeypatch.setenv("MODEL_SHA256", sha256_file(trained_model_dir / "model.joblib"))
        yield client, artifact_uri


def test_default_is_the_baked_model(monkeypatch, tmp_path):
    monkeypatch.delenv("MODEL_URI", raising=False)
    assert model_source.resolve(tmp_path) == (tmp_path, f"image:{tmp_path}")


def test_pinned_version_is_downloaded_and_verified(registry, tmp_path):
    model_dir, source = model_source.resolve(Path("/not/used"))
    assert source == f"models:/{MODEL}/1"
    assert (model_dir / "metadata.json").exists()


def test_hash_mismatch_is_refused(registry, monkeypatch):
    monkeypatch.setenv("MODEL_SHA256", "0" * 64)
    with pytest.raises(model_source.ModelSourceError, match="SHA-256 mismatch"):
        model_source.resolve(Path("/not/used"))


def test_unpinned_hash_is_refused(registry, monkeypatch):
    monkeypatch.delenv("MODEL_SHA256")
    with pytest.raises(model_source.ModelSourceError, match="MODEL_SHA256"):
        model_source.resolve(Path("/not/used"))


@pytest.mark.parametrize("uri", ["housing-price/1", f"models:/{MODEL}/latest", f"models:/{MODEL}@champion"])
def test_only_numeric_versions_are_accepted(registry, monkeypatch, uri):
    # Aliases move; a pin must not. Only an explicit version number is accepted.
    monkeypatch.setenv("MODEL_URI", uri)
    with pytest.raises(model_source.ModelSourceError, match="models:/<name>/<version>"):
        model_source.resolve(Path("/not/used"))


def test_model_from_another_sklearn_minor_is_refused(registry, trained_model_dir, tmp_path, monkeypatch):
    client, artifact_uri = registry
    odd = tmp_path / "odd"
    shutil.copytree(trained_model_dir, odd)
    meta = json.loads((odd / "metadata.json").read_text()) | {"sklearn_version": "0.1.0"}
    (odd / "metadata.json").write_text(json.dumps(meta))
    for name in model_source.FILES:
        client.upload(f"{artifact_uri}/odd", odd / name)
    client.create_version(MODEL, f"{artifact_uri}/odd", "run1", {})
    monkeypatch.setenv("MODEL_URI", f"models:/{MODEL}/2")
    with pytest.raises(model_source.ModelSourceError, match="scikit-learn 0.1.0"):
        model_source.resolve(Path("/not/used"))


def test_retrain_registers_a_candidate_unless_the_champion_is_better(monkeypatch, data_path):
    with FakeMlflow() as fake:
        monkeypatch.setenv("MLFLOW_TRACKING_URI", fake.url)
        monkeypatch.setattr(retrain, "DATA_URL", data_path.as_uri())

        assert retrain.main() == 0
        model = fake.models[MODEL]
        assert model["aliases"]["candidate"] == "1"
        run = next(iter(fake.runs.values()))
        assert run["status"] == "FINISHED"
        assert run["tags"]["quality_gate"] == "passed"
        assert run["metrics"]["r2"] >= 0.75
        tags = {t["key"]: t["value"] for t in model["versions"]["1"]["tags"]}
        assert len(tags["model_sha256"]) == 64

        # A champion that scores higher keeps the next version from becoming a candidate.
        client = MlflowClient(fake.url)
        client.set_alias(
            MODEL, "champion", client.create_version(MODEL, "mlflow-artifacts:/x", "run1", {"r2": 0.99})
        )
        assert retrain.main() == 0
        assert model["aliases"]["candidate"] == "1"


def test_retrain_refuses_tampered_data(monkeypatch, tmp_path, data_path):
    tampered = tmp_path / "housing.csv"
    tampered.write_bytes(data_path.read_bytes() + b"\n")
    monkeypatch.setattr(retrain, "DATA_URL", tampered.as_uri())
    with pytest.raises(ValueError, match="checksum mismatch"):
        retrain.fetch(retrain.DATA_URL, retrain.DATA_SHA256, tmp_path / "out.csv")


def test_basic_auth_is_sent_only_when_configured(monkeypatch):
    monkeypatch.delenv("MLFLOW_TRACKING_USERNAME", raising=False)
    assert MlflowClient("http://x").auth == ""
    monkeypatch.setenv("MLFLOW_TRACKING_USERNAME", "admin")
    monkeypatch.setenv("MLFLOW_TRACKING_PASSWORD", "s3cret")
    assert MlflowClient("http://x").auth == "Basic YWRtaW46czNjcmV0"
