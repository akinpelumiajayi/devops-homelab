#!/usr/bin/env bash
# Smoke test the API end to end. Exit code is non-zero on any failure.
set -euo pipefail
URL="${1:-https://housing.localtest.me}"

pass() { printf '  \033[32mPASS\033[0m %s\n' "$1"; }
fail() { printf '  \033[31mFAIL\033[0m %s\n' "$1"; exit 1; }

echo "Smoke testing $URL"

curl -sf "$URL/health/ready" | grep -q '"ready"' && pass "readiness" || fail "readiness"

body='{"houses":[{"longitude":-122.23,"latitude":37.88,"housing_median_age":41,"total_rooms":880,"total_bedrooms":129,"population":322,"households":126,"median_income":8.3252,"ocean_proximity":"NEAR BAY"}]}'
value=$(curl -sf -X POST "$URL/predict" -H 'content-type: application/json' -d "$body" | jq '.predicted_value_usd[0]')
awk -v v="$value" 'BEGIN { exit !(v > 300000 && v < 550000) }' \
  && pass "prediction $value USD (true value 452,600)" || fail "prediction out of range: $value"

code=$(curl -s -o /dev/null -w '%{http_code}' -X POST "$URL/predict" -H 'content-type: application/json' -d '{"houses":[]}')
[[ "$code" == "422" ]] && pass "rejects empty batch (422)" || fail "empty batch returned $code"

curl -sf "$URL/metrics" | grep -q '^predictions_total' && pass "metrics exposed" || fail "metrics"
echo "All smoke tests passed."
