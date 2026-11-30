"""FastAPI service that serves house-price predictions with Prometheus metrics."""

from __future__ import annotations

import json
import logging
import os
import random
import time
from contextlib import asynccontextmanager
from pathlib import Path
from typing import Literal

import joblib
import pandas as pd
from fastapi import FastAPI, HTTPException, Request, Response
from prometheus_client import CONTENT_TYPE_LATEST, Counter, Gauge, Histogram, generate_latest
from pydantic import BaseModel, Field

from housing import __version__
from housing.config import settings
from housing.data import FEATURES

logging.basicConfig(
    level=settings.log_level,
    format='{"ts":"%(asctime)s","level":"%(levelname)s","logger":"%(name)s","msg":"%(message)s"}',
)
log = logging.getLogger("housing.api")

# Metrics. Names follow Prometheus conventions so Grafana panels and alerts stay simple.
REQUESTS = Counter("http_requests_total", "HTTP requests", ["method", "path", "status"])
LATENCY = Histogram(
    "http_request_duration_seconds",
    "HTTP request latency",
    ["method", "path"],
    buckets=(0.005, 0.01, 0.025, 0.05, 0.1, 0.25, 0.5, 1, 2.5),
)
PREDICTIONS = Counter("predictions_total", "Rows scored by the model")
PREDICTED_VALUE = Histogram(
    "predicted_house_value_usd",
    "Distribution of predicted values",
    buckets=(50e3, 100e3, 150e3, 200e3, 250e3, 300e3, 400e3, 500e3),
)
INCOME_INPUT = Histogram(
    "input_median_income",
    "Distribution of median_income inputs, used as a drift signal",
    buckets=(1, 2, 3, 4, 5, 6, 8, 10, 15),
)
MODEL_INFO = Gauge("model_info", "Loaded model metadata", ["version", "algorithm", "data_sha256"])
MODEL_R2 = Gauge("model_test_r2", "R2 on the held-out test set at training time, not live accuracy")
TRAINING_QUANTILE = Gauge(
    "training_feature_quantile",
    "Quartiles of each feature in the training set, the baseline for drift alerts",
    ["feature", "quantile"],
)

STATE: dict = {}


@asynccontextmanager
async def lifespan(_: FastAPI):
    # Read at startup so tests and containers can point at any model directory.
    model_dir = Path(os.getenv("MODEL_DIR", str(settings.model_dir)))
    model_path = model_dir / "model.joblib"
    meta_path = model_dir / "metadata.json"
    STATE["model"] = joblib.load(model_path)
    STATE["meta"] = json.loads(meta_path.read_text())
    meta = STATE["meta"]
    MODEL_INFO.labels(meta["model_version"], meta["algorithm"], meta["data_sha256"][:12]).set(1)
    MODEL_R2.set(meta["metrics"]["r2"])
    for feature, quantiles in meta.get("training_stats", {}).items():
        for q, value in quantiles.items():
            TRAINING_QUANTILE.labels(feature, q).set(value)
    log.info("model loaded version=%s r2=%s", meta["model_version"], meta["metrics"]["r2"])
    yield
    STATE.clear()


app = FastAPI(title="California Housing API", version=__version__, lifespan=lifespan)


class House(BaseModel):
    longitude: float = Field(..., ge=-125, le=-114, examples=[-122.23])
    latitude: float = Field(..., ge=32, le=42, examples=[37.88])
    housing_median_age: float = Field(..., ge=0, le=100, examples=[41])
    total_rooms: float = Field(..., gt=0, examples=[880])
    total_bedrooms: float | None = Field(None, ge=0, examples=[129])
    population: float = Field(..., gt=0, examples=[322])
    households: float = Field(..., gt=0, examples=[126])
    median_income: float = Field(..., gt=0, le=20, description="In tens of thousands USD", examples=[8.33])
    ocean_proximity: Literal["<1H OCEAN", "INLAND", "ISLAND", "NEAR BAY", "NEAR OCEAN"]


class Batch(BaseModel):
    houses: list[House] = Field(..., min_length=1)


class Prediction(BaseModel):
    predicted_value_usd: list[float]
    model_version: str


@app.middleware("http")
async def observe(request: Request, call_next):
    start = time.perf_counter()
    response = await call_next(request)
    path = request.scope.get("route").path if request.scope.get("route") else "unmatched"
    if path != "/metrics":
        LATENCY.labels(request.method, path).observe(time.perf_counter() - start)
        REQUESTS.labels(request.method, path, str(response.status_code)).inc()
    return response


@app.get("/health/live")
def live() -> dict:
    return {"status": "alive"}


@app.get("/health/ready")
def ready() -> dict:
    if "model" not in STATE:
        raise HTTPException(503, "model not loaded")
    return {"status": "ready", "model_version": STATE["meta"]["model_version"]}


@app.get("/model")
def model_info() -> dict:
    if "meta" not in STATE:
        raise HTTPException(503, "model not loaded")
    return STATE["meta"]


@app.post("/predict", response_model=Prediction)
def predict(batch: Batch) -> Prediction:
    if len(batch.houses) > settings.max_batch:
        raise HTTPException(413, f"batch larger than {settings.max_batch}")
    if settings.chaos_error_rate and random.random() < settings.chaos_error_rate:  # noqa: S311
        raise HTTPException(500, "injected fault (CHAOS_ERROR_RATE)")
    frame = pd.DataFrame([h.model_dump() for h in batch.houses])[FEATURES]
    frame["total_bedrooms"] = frame["total_bedrooms"].astype(float)
    values = [round(float(v), 2) for v in STATE["model"].predict(frame)]
    PREDICTIONS.inc(len(values))
    for v, income in zip(values, frame["median_income"], strict=True):
        PREDICTED_VALUE.observe(v)
        INCOME_INPUT.observe(income)
    return Prediction(predicted_value_usd=values, model_version=STATE["meta"]["model_version"])


@app.get("/metrics")
def metrics() -> Response:
    return Response(generate_latest(), media_type=CONTENT_TYPE_LATEST)
