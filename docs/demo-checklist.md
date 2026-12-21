# Demo checklist: screenshots and recording

Capture these on the real machine after `make up` and save them in `docs/img/`. The README
already references every file marked as in use; the others are optional extras.

| File | In README | What to capture | How |
|---|---|---|---|
| `ci-pipeline.png` | yes | A green run showing all eight jobs | GitHub, Actions tab, latest run on `main` |
| `e2e-summary.png` | yes | The e2e job steps: smoke, load, rate limit and chaos | Same run, "End-to-end on kind" |
| `argocd-apps.png` | yes | `housing-api`, `mlops`, `monitoring-config` and `platform-policies` Synced and Healthy | https://argocd.localtest.me |
| `argocd-tree.png` | yes | The `housing-api` resource tree, all Healthy (crop out commit author details) | Argo CD, open the `housing-api` app |
| `rollout-canary.png` | yes | A canary mid-analysis at 20% | https://rollouts.localtest.me/rollouts/rollout/housing/housing-api. To hold it at 20%, run `kubectl argo rollouts pause housing-api -n housing` as soon as it starts, then `kubectl -n housing patch rollout housing-api --type merge -p '{"spec":{"paused":false}}'` |
| `rollout-promoted.png` | yes | The same rollout after promotion, analysis Successful | `make rollout` once it reaches step 4/4 |
| `rollout-abort.png` | no | An aborted canary after the bad-canary demo | `docs/progressive-delivery.md`, "Watch an automatic rollback" |
| `grafana.png` | yes | The dashboard while `make load ENV=prod` runs | https://grafana.localtest.me, "Housing API" |
| `mlflow.png` | yes | The `housing-price` model with a version, its tags and the `candidate` alias | `make retrain`, then https://mlflow.localtest.me (user `admin`, password in `~/.config/devops-homelab/mlflow-password`) |
| `exemplar-trace.png` | no | A latency exemplar opened as a trace, showing `model.predict` | Dashboard latency panel, click a dot |
| `logs-to-trace.png` | yes | A log line expanded with its TraceID link, next to the trace | Explore, split view, Loki and Tempo |
| `service-graph.png` | yes | Tempo's service graph | Explore, Tempo, Service Graph |
| `alerts.png` | yes | The housing-api rule group loaded | https://prometheus.localtest.me/alerts |
| `cosign-verify.png` | yes | Terminal output of `make verify-image` (needs gh 2.49 or newer) | Terminal |

## Recording (60 to 90 seconds)

Record the terminal with [asciinema](https://asciinema.org) or the screen with any recorder, then convert to `docs/img/demo.gif`.

1. `git commit` a one-line change and `git push`.
2. Cut to the Actions run turning green.
3. `make rollout` showing the canary steps and analysis passing.
4. `make chaos` ending with "Zero failed requests during pod loss."
5. Grafana with traffic flowing.

Keep it short and leave out typing pauses. Reviewers watch the first 20 seconds.
