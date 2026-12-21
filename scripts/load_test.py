"""Replay real rows from the dataset against the API to generate traffic.

Usage: python scripts/load_test.py --url https://housing.localtest.me --requests 500 --batch 10 --rps 40
Prints throughput, latency percentiles, error count and status codes. Grafana panels fill up while it runs.
The Gateway rate-limits the route to 50 req/s, so keep --rps under that unless you want to test the limit.
--income-scale 1.5 sends a richer market than the model was trained on, which moves the
input-drift panel and, if kept up, fires HousingInputDrift (see `make drift-demo`).
"""

from __future__ import annotations

import argparse
import json
import statistics
import time
import urllib.request
from collections import Counter
from concurrent.futures import ThreadPoolExecutor
from pathlib import Path

import pandas as pd

DATA = Path(__file__).resolve().parents[1] / "data" / "raw" / "housing.csv"


def rows(batch: int, n: int, income_scale: float = 1.0) -> list[list[dict]]:
    df = pd.read_csv(DATA).drop(columns=["median_house_value"])
    # Long drift runs need more rows than the dataset has: only then sample with replacement.
    df = df.sample(batch * n, random_state=7, replace=batch * n > len(df))
    df["median_income"] = (df["median_income"] * income_scale).clip(upper=15)
    df = df.astype(object).where(df.notna(), None)
    recs = df.to_dict(orient="records")
    return [recs[i : i + batch] for i in range(0, len(recs), batch)]


def call(url: str, houses: list[dict]) -> tuple[float, int]:
    body = json.dumps({"houses": houses}).encode()
    req = urllib.request.Request(url, body, {"content-type": "application/json"})  # noqa: S310
    start = time.perf_counter()
    try:
        with urllib.request.urlopen(req, timeout=10) as r:  # noqa: S310
            code = r.status
    except urllib.error.HTTPError as e:
        code = e.code
    except OSError:
        code = 0
    return time.perf_counter() - start, code


def main() -> None:
    p = argparse.ArgumentParser()
    p.add_argument("--url", default="http://localhost:8000")
    p.add_argument("--requests", type=int, default=300)
    p.add_argument("--batch", type=int, default=10)
    p.add_argument("--workers", type=int, default=8)
    p.add_argument("--rps", type=float, default=0, help="Target request rate. 0 means as fast as possible.")
    p.add_argument("--income-scale", type=float, default=1.0, help="Multiply median_income (drift).")
    a = p.parse_args()
    if not a.url.startswith(("http://", "https://")):
        p.error("--url must start with http:// or https://")

    payloads = rows(a.batch, a.requests, a.income_scale)
    url = a.url.rstrip("/") + "/predict"
    start = time.perf_counter()

    def paced(item: tuple[int, list[dict]]) -> tuple[float, int]:
        i, houses = item
        if a.rps > 0:
            time.sleep(max(0.0, start + i / a.rps - time.perf_counter()))
        return call(url, houses)

    with ThreadPoolExecutor(a.workers) as pool:
        results = list(pool.map(paced, enumerate(payloads)))
    wall = time.perf_counter() - start

    lat = sorted(r[0] * 1000 for r in results)
    errors = sum(1 for r in results if r[1] != 200)
    q = statistics.quantiles(lat, n=100)
    print(f"requests={len(results)} rows_scored={len(results) * a.batch} errors={errors}")
    print(f"throughput={len(results) / wall:.1f} req/s wall={wall:.1f}s")
    print(f"latency_ms p50={q[49]:.1f} p95={q[94]:.1f} p99={q[98]:.1f}")
    print("status " + " ".join(f"{code}={n}" for code, n in sorted(Counter(r[1] for r in results).items())))


if __name__ == "__main__":
    main()
