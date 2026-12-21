#!/usr/bin/env bash
# Send the retrain trigger the webhook Alertmanager sends when HousingInputDrift fires,
# without waiting 30 minutes for real drift. Prints what the trigger did: started (and
# the Job's name), busy, cooldown, or ignored.
#
#   make retrain-trigger-test
set -euo pipefail

port=18080
kubectl -n mlops port-forward svc/retrain-trigger "$port:8080" >/dev/null 2>&1 &
pf=$!
trap 'kill $pf 2>/dev/null || true' EXIT
for _ in $(seq 1 30); do curl -sf "http://127.0.0.1:$port/healthz" >/dev/null && break; sleep 0.5; done

# The fields of an Alertmanager v4 webhook that the trigger reads, plus a few for realism.
curl -sS -X POST "http://127.0.0.1:$port/alerts" -H 'content-type: application/json' -d '{
  "version": "4",
  "status": "firing",
  "receiver": "retrain-trigger",
  "groupLabels": {"alertname": "HousingInputDrift"},
  "alerts": [{
    "status": "firing",
    "labels": {"alertname": "HousingInputDrift", "severity": "info"},
    "annotations": {"summary": "Live median_income has drifted from the training distribution"}
  }]
}'
echo
