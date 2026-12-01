# Demo checklist: screenshots and recording

Capture these on the real machine after `make up`, save them in `docs/img/`, then
uncomment the screenshot block in the README.

| File | What to capture | How |
|---|---|---|
| `ci-pipeline.png` | A green run showing all six jobs | GitHub, Actions tab, latest run on `main` |
| `e2e-summary.png` | The e2e job summary with smoke, load and chaos results | Same run, "End-to-end on kind" summary |
| `argocd.png` | `housing-api` and `monitoring-config` Synced and Healthy | http://argocd.localtest.me |
| `rollout-canary.png` | A canary mid-analysis at 20% | `make rollout`, or http://rollouts.localtest.me |
| `rollout-abort.png` | An aborted canary after the bad-canary demo | `docs/progressive-delivery.md`, "Watch an automatic rollback" |
| `grafana.png` | The dashboard while `make load` runs | http://grafana.localtest.me, "Housing API" |
| `exemplar-trace.png` | A latency exemplar opened as a trace, showing `model.predict` | Dashboard latency panel, click a dot |
| `logs-to-trace.png` | A log line expanded with its TraceID link, next to the trace | Explore, split view, Loki and Tempo |
| `service-graph.png` | Tempo's service graph | Explore, Tempo, Service Graph |
| `alerts.png` | Rules loaded, ideally one firing | http://prometheus.localtest.me/alerts |
| `cosign-verify.png` | Terminal output of `make verify-image` | Terminal |

## Recording (60 to 90 seconds)

Record the terminal with [asciinema](https://asciinema.org) or the screen with any recorder, then convert to `docs/img/demo.gif`.

1. `git commit` a one-line change and `git push`.
2. Cut to the Actions run turning green.
3. `make rollout` showing the canary steps and analysis passing.
4. `make chaos` ending with "Zero failed requests during pod loss."
5. Grafana with traffic flowing.

Keep it short and leave out typing pauses. Reviewers watch the first 20 seconds.
