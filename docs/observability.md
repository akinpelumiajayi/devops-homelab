# Observability: metrics, logs and traces, linked

All three signals land in one Grafana and share one key, the request's trace ID.
Any of them can be the starting point, and the others are one click away.

```mermaid
flowchart LR
  api[housing-api pod] -->|/metrics, OpenMetrics with exemplars| prom[Prometheus]
  api -->|stdout, one JSON object per line| alloy[Grafana Alloy] --> loki[Loki]
  api -->|OTLP/HTTP spans| tempo[Tempo]
  tempo -->|service graph and span metrics| prom
  prom --> graf[Grafana]
  loki --> graf
  tempo --> graf
```

| Signal | Produced by | Stored in | Carries the trace ID as |
|---|---|---|---|
| Metrics | `prometheus_client` in `api.py` | Prometheus | Exemplar on `http_request_duration_seconds` and `http_requests_total` |
| Logs | `JsonFormatter` in `telemetry.py` | Loki, shipped by Alloy | `trace_id` field in every line, structured metadata in Loki |
| Traces | OpenTelemetry FastAPI instrumentation plus a `model.predict` span | Tempo | The trace itself |

## The three jumps

- **Metric to trace:** on the dashboard's latency panel, each dot is an exemplar. Click one, then "Query with Tempo" to open the trace of that exact request.
- **Log to trace:** in Explore (Loki), or the dashboard's log panel, expand a line. The `TraceID` derived field links to Tempo.
- **Trace to logs:** in a Tempo trace, "Logs for this span" opens Loki filtered to that trace ID.

Tempo's metrics generator also writes request rates and latencies per span, plus a service graph, into Prometheus. Explore, Tempo, "Service Graph" draws it.

## What a trace looks like

```
POST /predict                       12.4 ms   (FastAPI instrumentation)
└── model.predict                    9.8 ms   batch.size=10, model.version=1.0.0
```

The split shows whether a slow request was slow in the model or around it: validation, serialisation, the network.

## A log line

```json
{"ts": "2026-12-01T00:42:11+0000", "level": "INFO", "logger": "housing.api", "msg": "POST /predict 200",
 "trace_id": "b58f8cd48ccc6c0ea31ffaff3a2242a4", "span_id": "965b6dd9ed2295b8",
 "method": "POST", "path": "/predict", "status": 200, "duration_ms": 45.7}
```

Probes and scrapes are logged at DEBUG, so INFO shows real traffic only.

## Design choices

- **Alloy rather than Promtail.** Promtail is end-of-life, and Alloy is its successor. It reads logs through the Kubernetes API, so it needs no hostPath mounts and runs as a single replica.
- **The app sends spans to Tempo directly over OTLP.** In a single-service lab a collector in between adds a hop with no benefit. Alloy can take that role later without changing the app, because only `OTEL_EXPORTER_OTLP_ENDPOINT` would change.
- **Spans are always recorded, and exported only when configured.** Trace IDs appear in logs and exemplars even in CI, where there's no Tempo (`OTEL_TRACES_EXPORTER=none`).
- **One uvicorn worker per pod.** `prometheus_client` keeps counters per process. With several workers, each scrape would see whichever worker answered. Scaling is the HPA's job.
- **Retention is 72 hours for logs and traces, 7 days for metrics,** all on local volumes. That's enough for a lab, and a few gigabytes at most.
