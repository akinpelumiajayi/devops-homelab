"""Download the California Housing dataset and verify its checksum.

Source: 1990 US Census, block-group level, 20,640 rows.
Published by Pace & Barry (1997), mirrored in the handson-ml2 repository.
The SHA-256 pin makes the training data reproducible: CI fails if the file changes.
"""

from __future__ import annotations

import hashlib
import sys
import urllib.request
from pathlib import Path

URL = "https://raw.githubusercontent.com/ageron/handson-ml2/master/datasets/housing/housing.csv"
SHA256 = "8a3727f4cf54ac1a327f69b1d5b4db54c5834ea81c6e4efc0d163300022a685e"
DEST = Path(__file__).parent / "raw" / "housing.csv"


def sha256(path: Path) -> str:
    return hashlib.sha256(path.read_bytes()).hexdigest()


def main() -> int:
    if DEST.exists() and sha256(DEST) == SHA256:
        print(f"OK  {DEST} already present, checksum matches")
        return 0
    DEST.parent.mkdir(parents=True, exist_ok=True)
    print(f"GET {URL}")
    urllib.request.urlretrieve(URL, DEST)  # noqa: S310 (pinned https URL)
    digest = sha256(DEST)
    if digest != SHA256:
        print(f"FAIL checksum mismatch: got {digest}", file=sys.stderr)
        DEST.unlink()
        return 1
    print(f"OK  saved {DEST} ({DEST.stat().st_size:,} bytes)")
    return 0


if __name__ == "__main__":
    sys.exit(main())
