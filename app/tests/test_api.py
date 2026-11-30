HOUSE = {
    "longitude": -122.23,
    "latitude": 37.88,
    "housing_median_age": 41,
    "total_rooms": 880,
    "total_bedrooms": 129,
    "population": 322,
    "households": 126,
    "median_income": 8.3252,
    "ocean_proximity": "NEAR BAY",
}


def test_health_endpoints(client):
    assert client.get("/health/live").json() == {"status": "alive"}
    assert client.get("/health/ready").json()["status"] == "ready"


def test_predict_returns_plausible_value(client):
    r = client.post("/predict", json={"houses": [HOUSE]})
    assert r.status_code == 200
    value = r.json()["predicted_value_usd"][0]
    # The real label for this row is 452,600 USD.
    assert 300_000 < value < 550_000


def test_predict_accepts_missing_bedrooms(client):
    house = {**HOUSE, "total_bedrooms": None}
    assert client.post("/predict", json={"houses": [house]}).status_code == 200


def test_invalid_input_is_rejected(client):
    bad = {**HOUSE, "latitude": 51.38}
    assert client.post("/predict", json={"houses": [bad]}).status_code == 422


def test_metrics_are_exposed(client):
    client.post("/predict", json={"houses": [HOUSE, HOUSE]})
    body = client.get("/metrics").text
    assert "predictions_total" in body
    assert 'http_requests_total{method="POST",path="/predict",status="200"}' in body
    assert "model_test_r2" in body


def test_model_endpoint_reports_lineage(client):
    meta = client.get("/model").json()
    assert meta["model_version"]
    assert len(meta["data_sha256"]) == 64


def test_training_baseline_is_exported_for_drift(client):
    body = client.get("/metrics").text
    assert 'training_feature_quantile{feature="median_income",quantile="0.5"}' in body


def test_chaos_error_rate_injects_500s(client, monkeypatch):
    from dataclasses import replace

    import housing.api as api

    monkeypatch.setattr(api, "settings", replace(api.settings, chaos_error_rate=1.0))
    assert client.post("/predict", json={"houses": [HOUSE]}).status_code == 500
