"""Pin a registered model version in the prod overlay: the GitOps promotion step.

    python scripts/promote_model.py                 # the version aliased `candidate`
    python scripts/promote_model.py --version 7     # a specific version (also for rollbacks)

Writes MODEL_URI and MODEL_SHA256 into k8s/overlays/prod/model.yaml and moves the
`champion` alias to that version. Commit and push the file: Argo CD syncs it, and the
changed pod template makes Argo Rollouts release the new model as a canary, gated on
its R2 like any other release.

Talks to MLflow through the Gateway (https://mlflow.localtest.me, lab CA trusted with
make trust-ca) unless
MLFLOW_TRACKING_URI says otherwise; MLFLOW_TRACKING_USERNAME/PASSWORD are sent when set.
"""

from __future__ import annotations

import argparse
import os
import re
import sys
from pathlib import Path

ROOT = Path(__file__).resolve().parents[1]
sys.path.insert(0, str(ROOT / "app" / "src"))

from housing.registry import MlflowClient, RegistryError  # noqa: E402

PIN_FILE = ROOT / "k8s" / "overlays" / "prod" / "model.yaml"


def write_pin(uri: str, sha256: str) -> None:
    text = PIN_FILE.read_text()
    for name, value in (("MODEL_URI", uri), ("MODEL_SHA256", sha256)):
        text, n = re.subn(
            rf'(- name: {name}\n\s+value: )"[^"]*"',
            rf'\g<1>"{value}"',
            text,
        )
        if n != 1:
            raise SystemExit(f"could not find {name} in {PIN_FILE}")
    PIN_FILE.write_text(text)


def main() -> int:
    parser = argparse.ArgumentParser(
        description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter
    )
    parser.add_argument("--version", help="registered version to pin (default: the `candidate` alias)")
    parser.add_argument("--model", default=os.getenv("MODEL_NAME", "housing-price"))
    parser.add_argument("--min-r2", type=float, default=0.75)
    args = parser.parse_args()

    port = os.getenv("TF_VAR_https_port", "443")
    default_uri = "https://mlflow.localtest.me" + ("" if port == "443" else f":{port}")
    client = MlflowClient(os.getenv("MLFLOW_TRACKING_URI", default_uri))
    try:
        mv = (
            client.get_version(args.model, args.version)
            if args.version
            else client.get_alias(args.model, "candidate")
        )
    except RegistryError as e:
        raise SystemExit(f"registry lookup failed: {e}") from e
    if mv is None:
        raise SystemExit("no `candidate` version yet: run `make retrain` first, or pass --version")

    sha256 = mv.tags.get("model_sha256", "")
    r2 = float(mv.tags.get("r2", "nan"))
    if not re.fullmatch(r"[a-f0-9]{64}", sha256):
        raise SystemExit(
            f"version {mv.version} has no model_sha256 tag; only versions from housing.retrain can be pinned"
        )
    if not r2 >= args.min_r2:  # also refuses NaN
        raise SystemExit(f"version {mv.version} has R2 {r2}, below the {args.min_r2} gate")

    uri = f"models:/{args.model}/{mv.version}"
    write_pin(uri, sha256)
    client.set_alias(args.model, "champion", mv.version)
    print(f"Pinned {uri} (R2 {r2}, sha256 {sha256[:12]}) in {PIN_FILE.relative_to(ROOT)}")
    print("`champion` now points at it. Release it with:")
    print(f'  git commit -am "model: promote {uri}" && git push')
    return 0


if __name__ == "__main__":
    sys.exit(main())
