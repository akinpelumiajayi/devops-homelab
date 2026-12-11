"""Decide where the API loads its model from.

Default: the model baked into the image at build time (MODEL_DIR).
Registry: when MODEL_URI is set (models:/<name>/<version>), download that version from
MLflow and refuse to start unless its SHA-256 matches MODEL_SHA256. Both values are
pinned in Git by `make promote-model`, so the model is as immutable as the image digest.
"""

from __future__ import annotations

import json
import os
import re
from pathlib import Path

import sklearn

from housing.registry import MlflowClient, sha256_file

URI_PATTERN = re.compile(r"^models:/(?P<name>[\w.-]+)/(?P<version>\d+)$")
FILES = ("model.joblib", "metadata.json")


class ModelSourceError(RuntimeError):
    """The pinned model could not be fetched or failed an integrity check."""


def same_minor(a: str, b: str) -> bool:
    return a.split(".")[:2] == b.split(".")[:2]


def resolve(default_dir: Path) -> tuple[Path, str]:
    """Return (directory holding model.joblib and metadata.json, human-readable source)."""
    uri = os.getenv("MODEL_URI", "").strip()
    if not uri:
        return default_dir, f"image:{default_dir}"

    match = URI_PATTERN.match(uri)
    if not match:
        raise ModelSourceError(f"MODEL_URI must look like models:/<name>/<version>, got {uri!r}")
    expected = os.getenv("MODEL_SHA256", "").strip()
    if not re.fullmatch(r"[a-f0-9]{64}", expected):
        raise ModelSourceError("MODEL_SHA256 must be set to the 64-hex digest pinned with MODEL_URI")

    client = MlflowClient(os.environ.get("MLFLOW_TRACKING_URI", "http://mlflow.mlops.svc:5000"))
    version = client.get_version(match["name"], match["version"])
    dest = Path(os.getenv("MODEL_CACHE_DIR", "/tmp/model"))  # noqa: S108 (emptyDir mount)
    for name in FILES:
        client.download(version.source, name, dest)

    actual = sha256_file(dest / "model.joblib")
    if actual != expected:
        raise ModelSourceError(f"{uri} SHA-256 mismatch: registry served {actual}, Git pins {expected}")
    trained_with = json.loads((dest / "metadata.json").read_text()).get("sklearn_version", "")
    if trained_with and not same_minor(trained_with, sklearn.__version__):
        raise ModelSourceError(
            f"{uri} was trained with scikit-learn {trained_with}, "
            f"this image has {sklearn.__version__}; retrain it"
        )
    return dest, uri
