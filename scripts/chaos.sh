#!/usr/bin/env bash
# Kill one API pod while traffic flows. Shows self-healing and zero-downtime behaviour.
set -euo pipefail
NS="${NS:-housing}"
URL="${1:-https://housing.localtest.me}"

pod=$(kubectl -n "$NS" get pods -l app.kubernetes.io/name=housing-api -o name | shuf -n1)
echo "Deleting $pod while polling $URL/health/ready every 0.2s for 30s"

kubectl -n "$NS" delete "$pod" --wait=false
ok=0; bad=0
end=$((SECONDS + 30))
while (( SECONDS < end )); do
  if curl -sf -m 1 "$URL/health/ready" >/dev/null; then ok=$((ok + 1)); else bad=$((bad + 1)); fi
  sleep 0.2
done

echo "Requests OK: $ok   Failed: $bad"
kubectl -n "$NS" get pods -l app.kubernetes.io/name=housing-api
if (( bad == 0 )); then
  echo "Zero failed requests during pod loss."
else
  echo "Some requests failed. Check replicas, PDB and the preStop hook."
  exit 1
fi
