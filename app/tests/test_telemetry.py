import json
import logging

from opentelemetry import trace

from housing import api  # noqa: F401  (configures the tracer provider)
from housing.telemetry import JsonFormatter


def _record(msg: str, *args) -> logging.LogRecord:
    return logging.LogRecord("test", logging.INFO, __file__, 1, msg, args, None)


def test_log_line_is_valid_json_and_carries_the_trace_id():
    record = _record('client sent "%s"', "odd input")
    record.fields = {"path": "/predict", "status": 200}
    with trace.get_tracer("test").start_as_current_span("request"):
        entry = json.loads(JsonFormatter().format(record))
    # Quotes in the message used to break the old printf-style JSON format.
    assert entry["msg"] == 'client sent "odd input"'
    assert len(entry["trace_id"]) == 32
    assert len(entry["span_id"]) == 16
    assert entry["path"] == "/predict" and entry["status"] == 200


def test_log_line_outside_a_trace_has_no_trace_id():
    entry = json.loads(JsonFormatter().format(_record("startup")))
    assert "trace_id" not in entry
