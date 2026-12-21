# Progressive delivery: canary releases with automatic rollback

Prod (`k8s/overlays/prod`) is released by Argo Rollouts, not by a plain rolling update.
A new image only reaches all users after Prometheus says it is healthy.

## How a release flows

```mermaid
sequenceDiagram
  participant CI as GitHub Actions
  participant Git
  participant Argo as Argo CD
  participant R as Argo Rollouts
  participant P as Prometheus
  CI->>Git: pin prod overlay to signed digest
  Argo->>Git: detect commit, sync
  Argo->>R: Deployment template changed
  R->>R: start canary pods, set HTTPRoute weights 80/20
  R->>R: start AnalysisRun (synthetic traffic Job)
  loop every 30s, 4 times
    R->>P: canary error ratio, p95 latency, model R2
  end
  alt all checks pass
    R->>R: 50% for 60s, then 100%, canary becomes stable
  else any check fails
    R->>R: abort, 100% back to stable, scale canary down
  end
```

## The moving parts

| File | Role |
|---|---|
| `rollout.yaml` | Canary steps. Reuses the base Deployment's pod template through `workloadRef`, so dev and prod run the same pod spec |
| `analysis-template.yaml` | Four checks: synthetic traffic, error ratio at or below 2%, p95 at or below 500 ms, model R2 at or above 0.75 |
| `canary-service.yaml` | Service the controller points at canary pods only |
| `kustomization.yaml` (HTTPRoute patch) | Adds the canary Service to the API's HTTPRoute at weight 0. Argo Rollouts' Gateway API plugin moves the weights (80/20, 50/50, 100/0); the Argo CD app ignores that field so self-heal never resets a release in flight |
| `networkpolicy-analysis.yaml` | Lets the analysis Job reach the API through the default-deny policy |
| `k8s/base/podmonitor.yaml` | Scrapes pods directly and copies `rollouts-pod-template-hash` onto every series, so queries can isolate the canary |

Two choices are worth explaining:

- **Pods are scraped through a PodMonitor, not a ServiceMonitor.** During a canary the stable Service only selects stable pods, so a ServiceMonitor would never see the canary. If you also scraped the canary Service, every pod would be counted twice in steady state.
- **The analysis brings its own traffic.** A homelab has no real users, so a canary with no traffic would pass every check without testing anything. The Job sends requests to `housing-api-canary` for 2.5 minutes, so the metrics measure something real.

## Watch a healthy release

```bash
make rollout          # live view of steps, weights and analysis
```

Or open the read-only dashboard at https://rollouts.localtest.me.

## Watch an automatic rollback

The API has a fault switch, `CHAOS_ERROR_RATE`, which is 0 by default. Turn it on in prod through Git, the same way as any other change:

```yaml
# add to the patches list in k8s/overlays/prod/kustomization.yaml
  - target: { kind: Deployment, name: housing-api }
    patch: |
      - op: add
        path: /spec/template/spec/containers/0/env/-
        value:
          name: CHAOS_ERROR_RATE
          value: "0.3"
```

The `/-` appends to the container's `env`, leaving the model pin from `model.yaml` in place.

```bash
git commit -am "demo: ship a bad canary" && git push
make rollout
```

What you should see:

1. Argo CD syncs and the Rollout starts a canary at 20%.
2. The synthetic-traffic Job reports about 30% failures and the `error-ratio` metric fails.
3. The Rollout aborts, sends 100% of traffic back to the stable pods, and scales the canary down after 30 seconds.
4. Users on `housing.localtest.me` never see more than the 20% slice of errors, and only for the length of one analysis interval.

Recover with `git revert HEAD && git push`. The Rollout sees that the desired template matches stable again and goes back to Healthy.
