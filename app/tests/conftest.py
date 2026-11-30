from __future__ import annotations

from pathlib import Path

import pytest

REPO = Path(__file__).resolve().parents[2]
DATA = REPO / "data" / "raw" / "housing.csv"


@pytest.fixture(scope="session")
def data_path() -> Path:
    return DATA


@pytest.fixture(scope="session")
def trained_model_dir(tmp_path_factory) -> Path:
    from housing.train import train

    out = tmp_path_factory.mktemp("model")
    train(DATA, out, min_r2=0.75)
    return out


@pytest.fixture(scope="session")
def client(trained_model_dir):
    from fastapi.testclient import TestClient

    mp = pytest.MonkeyPatch()
    mp.setenv("MODEL_DIR", str(trained_model_dir))
    from housing.api import app

    with TestClient(app) as c:
        yield c
    mp.undo()
