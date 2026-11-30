"""Runtime settings, read from environment variables (12-factor style)."""

from __future__ import annotations

import os
from dataclasses import dataclass
from pathlib import Path


@dataclass(frozen=True)
class Settings:
    model_dir: Path = Path(os.getenv("MODEL_DIR", "/app/model"))
    data_path: Path = Path(os.getenv("DATA_PATH", "data/raw/housing.csv"))
    min_r2: float = float(os.getenv("MIN_R2", "0.75"))
    max_batch: int = int(os.getenv("MAX_BATCH", "500"))
    log_level: str = os.getenv("LOG_LEVEL", "INFO")
    # Share of /predict calls that fail on purpose. 0 in normal use. Set it to show a
    # canary failing its analysis and rolling back (see docs/progressive-delivery.md).
    chaos_error_rate: float = float(os.getenv("CHAOS_ERROR_RATE", "0"))
    random_state: int = 42


settings = Settings()
