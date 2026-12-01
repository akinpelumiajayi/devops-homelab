# DevOps Homelab: ML price API on Kubernetes, built from scratch

[![ci](https://github.com/akinpelumiajayi/devops-homelab/actions/workflows/ci.yml/badge.svg)](https://github.com/akinpelumiajayi/devops-homelab/actions/workflows/ci.yml)
![licence](https://img.shields.io/badge/licence-MIT-blue)

A full platform on one machine. Ansible prepares the host. Terraform builds a 3-node Kubernetes cluster and installs the platform. GitHub Actions tests every commit, scans the image, runs it end to end on a throwaway cluster, then signs it. Argo CD deploys it from Git, and Argo Rollouts releases it as a canary that rolls back automatically if Prometheus sees a problem.

The workload is a house-price API trained on a real public dataset: the California Housing data from the 1990 US Census, 20,640 rows. The model scores R2 0.838 on held-out data and cuts error by 65% against a naive baseline.

<!--
Screenshots: capture them with docs/demo-checklist.md, save to docs/img/, then uncomment.
![demo](docs/img/demo.gif)
| Argo Rollouts canary | Grafana |
|---|---|
| ![canary](docs/img/rollout-canary.png) | ![grafana](docs/img/grafana.png) |
-->

## What this proves

| Skill | Where to look | Evidence |
|---|---|---|
| Infrastructure as Code | `terraform/` with two modules, pinned providers and charts, sensitive vars | `terraform validate` and `tflint` in CI |
| Configuration management | `ansible/` with 5 roles, passes ansible-lint production profile | `docs/evidence/06-ansible-runs.txt` shows changed=0 on rerun |
| Containers | Multi-stage `app/Dockerfile`, base pinned by digest, non-root, model trained at build time | Trivy and checkov in CI |
| Kubernetes | Kustomize base plus dev and prod overlays, HPA, PDB, NetworkPolicy, probes, preStop drain, restricted Pod Security | kubeconform strict on 1.31, checkov |
| End-to-end testing | Every commit runs on a real 3-node kind cluster through ingress-nginx | `e2e` job summary: smoke, 5,000-row load test, pod-kill chaos |
| GitOps | Argo CD with auto-sync, prune and self-heal; prod pinned by image digest | `terraform/modules/platform/values/argocd-apps.yaml` |
| Progressive delivery | Argo Rollouts canary with Prometheus analysis and automatic rollback | `k8s/overlays/prod/`, `docs/progressive-delivery.md` |
| Supply chain security | cosign keyless signing, SPDX SBOM attestation, SLSA provenance, SHA-pinned actions, Dependabot | `publish` job, `make verify-image` |
| Observability | Metrics (Prometheus), logs (Loki and Alloy) and traces (Tempo and OpenTelemetry), linked by trace ID; 5 alerts with runbooks; 11-panel dashboard | `monitoring/`, `docs/observability.md`, `docs/runbook.md` |
| MLOps | Data checksum, schema validation, quality gate, model lineage, drift alert against training quartiles | `app/src/housing/`, `docs/evidence/02-training-run.txt` |

## Architecture

```mermaid
flowchart LR
  dev[git push] --> gha[GitHub Actions]
  gha -->|test, lint, train, gate, scan, e2e on kind| gha
  gha -->|push, cosign sign, SBOM, provenance| ghcr[(GHCR image)]
  gha -->|pin digest| repo[(Git repo)]

  subgraph host[Ubuntu host, set up by Ansible]
    subgraph kind[kind cluster, built by Terraform]
      argo[Argo CD] -->|sync k8s/overlays/prod| ro[Argo Rollouts]
      ro -->|canary 20% → 50% → 100%| api[housing-api pods x2..6]
      ro -->|analysis queries| prom
      ing[ingress-nginx] --> api
      prom[Prometheus] -->|scrape /metrics + exemplars| api
      api -->|OTLP spans| tempo[Tempo]
      alloy[Alloy] -->|pod logs| loki[Loki]
      prom --> graf[Grafana]
      loki --> graf
      tempo --> graf
      prom --> am[Alertmanager]
    end
  end

  repo --> argo
  ghcr --> api
  user[You] -->|housing.localtest.me| ing
```

The full design write-up, with the reasoning behind each choice, is in `docs/architecture.md`.

## CI/CD pipeline

```mermaid
flowchart LR
  app[app<br/>ruff, pytest, train + R2 gate] --> build
  iac[iac<br/>terraform, tflint, ansible-lint,<br/>yamllint, kubeconform, checkov] --> build
  build[build<br/>image, smoke test, Trivy] --> e2e[e2e<br/>kind + ingress-nginx,<br/>smoke, load, chaos]
  e2e --> publish[publish<br/>push, cosign sign,<br/>SBOM, SLSA provenance]
  publish --> gitops[gitops<br/>pin digest in prod overlay]
```

Pull requests run everything up to `e2e`. Only `main` publishes. The image that ships is the exact tarball that passed the scan and the end-to-end run. Every third-party action is pinned to a commit SHA, and Dependabot keeps the pins, Python dependencies, base image digest and Terraform providers current.

## Repository layout

```
app/            FastAPI service, training pipeline, 20 tests, Dockerfile
data/           Real dataset plus a fetch script pinned by SHA-256
terraform/      kind cluster module and platform module (ingress, monitoring, Argo CD, Argo Rollouts)
ansible/        Host roles: common, firewall, docker, k8s_tools, homelab
k8s/            Kustomize base, dev overlay (plain Deployment) and prod overlay (canary Rollout, owned by Argo CD)
monitoring/     PrometheusRule alerts and Grafana dashboard
.github/        CI/CD pipeline, e2e kind config, Dependabot
scripts/        bootstrap, smoke test, load test, chaos test
docs/           Architecture, progressive delivery, runbook, demo checklist, captured evidence
```

## Run it

You need an Ubuntu 22.04 or 24.04 machine with 8 GB RAM and 4 CPUs. An old laptop or a mini PC works.

### Option A: one command

```bash
curl -sL https://raw.githubusercontent.com/akinpelumiajayi/devops-homelab/main/scripts/bootstrap.sh | bash
```

### Option B: step by step

```bash
git clone https://github.com/akinpelumiajayi/devops-homelab.git && cd devops-homelab

make provision                               # Ansible installs Docker, kubectl, kind, helm, terraform, cosign, rollouts plugin
export TF_VAR_grafana_admin_password='pick-a-strong-one'
make up                                      # Terraform: cluster + ingress + monitoring + Argo CD + Argo Rollouts
make dev-deploy                              # build the image, load it into kind, deploy to housing-dev
make smoke                                   # 4 end-to-end checks through the ingress
make load                                    # replay 5,000 real dataset rows, then open Grafana
make chaos                                   # kill a pod under traffic and count failed requests
make smoke ENV=prod                          # same checks against the Argo CD managed canary deployment
make rollout                                 # watch the prod canary step by step
make verify-image                            # check the signature and provenance of the image prod runs
make down                                    # tear it all down
```

Open these once `make up` finishes. No DNS setup is needed because `*.localtest.me` points at 127.0.0.1.

| Service | URL | Login |
|---|---|---|
| API docs, dev | http://housing-dev.localtest.me/docs | none |
| API docs, prod (Argo CD) | http://housing.localtest.me/docs | none |
| Grafana | http://grafana.localtest.me | admin / your TF_VAR password |
| Prometheus | http://prometheus.localtest.me | none |
| Argo CD | http://argocd.localtest.me | admin / run `make argocd-password` |
| Argo Rollouts (read-only) | http://rollouts.localtest.me | none |

### GitOps flow

1. Push this repo to GitHub. The first green run on `main` publishes the signed image to GHCR.
2. In GitHub, open Packages, select `housing-api` and set visibility to public so kind pulls it without a secret.
3. CI writes the image digest into `k8s/overlays/prod/kustomization.yaml`.
4. Argo CD syncs the commit and Argo Rollouts runs the canary. If the analysis fails, it rolls back on its own.

Every deploy is a Git commit. A manual rollback is `git revert`.

## Progressive delivery

Prod releases go through four Prometheus-backed checks before they reach all users:

| Check | Pass condition |
|---|---|
| Synthetic traffic | A Job sends requests to the canary for 2.5 minutes; at most 2% fail |
| Error ratio | Canary 5xx share at or below 2% |
| p95 latency | Canary p95 on `/predict` at or below 500 ms |
| Model quality | The canary's model meets the R2 gate |

The API has a fault switch, `CHAOS_ERROR_RATE`, so you can ship a deliberately bad canary and watch it get rejected. See `docs/progressive-delivery.md`.

## The ML service

| Endpoint | Purpose |
|---|---|
| `POST /predict` | Score 1 to 500 houses per call |
| `GET /model` | Version, metrics, data checksum, training quartiles, training time |
| `GET /health/live`, `/health/ready` | Kubernetes probes |
| `GET /metrics` | Prometheus metrics |

The pipeline guards quality at every step:

1. `data/fetch_data.py` checks the file's SHA-256, so the training data never changes silently.
2. `housing/data.py` validates columns, row count, categories, coordinate bounds and null share.
3. `housing/train.py` fails the Docker build if test R2 drops below 0.75, and records the training-set quartiles of every feature in the model metadata.
4. The API exports the model's held-out test R2 and those training quartiles as metrics, alongside the live input distribution. Prometheus alerts when the live median of `median_income` moves more than half an interquartile range away from the training median. The baseline comes from the model, so a retrain moves it with no manual edits.

The API has no ground-truth labels when it makes a prediction, so it can't measure live accuracy. It watches input drift as the early warning sign instead. Capturing delayed labels to compute live error is on the roadmap below.

Results from the run in `docs/evidence/02-training-run.txt`:

| Metric | Model | Naive baseline |
|---|---|---|
| R2 | 0.838 | 0 |
| MAE | $30,575 | $87,404 |
| RMSE | $46,020 | n/a |

## Security

Supply chain:
- Images are signed with cosign using GitHub OIDC (keyless, so there's no key to leak), with an SPDX SBOM attached as a signed attestation and SLSA build provenance recorded.
- Prod runs an image digest, never a mutable tag. `make verify-image` checks the signature and provenance of exactly what prod runs.
- All GitHub Actions are pinned to commit SHAs and the base image is pinned by digest. Dependabot opens grouped update PRs.
- Trivy blocks any image with a fixable HIGH or CRITICAL CVE and uploads results to GitHub code scanning.

Runtime:
- Containers run as UID 10001 with a read-only root filesystem, no privilege escalation and all Linux capabilities dropped.
- The app namespaces enforce the `restricted` Pod Security Standard, and the e2e job proves the pods pass it.
- NetworkPolicy denies all ingress, then allows only ingress-nginx, Prometheus and the canary analysis Job.
- Secrets never enter Git. Grafana's password comes from `TF_VAR_grafana_admin_password` and Terraform marks it sensitive.
- Ansible enables ufw with a rate limit on SSH and turns off root and password login.

## How it's verified

Every push runs the full pipeline, and the job summaries on the [Actions tab](https://github.com/akinpelumiajayi/devops-homelab/actions/workflows/ci.yml) hold the results:

| Check | Where |
|---|---|
| ruff, 20 pytest tests, training quality gate with a model card | `app` job |
| terraform fmt and validate, tflint, ansible-lint (production profile), yamllint, kubeconform strict on rendered overlays, checkov | `iac` job |
| Container smoke test, Trivy CVE scan | `build` job |
| Smoke test, 5,000-row load test with zero errors, pod-kill chaos test with zero failed requests, all through ingress-nginx on a 3-node kind cluster | `e2e` job |
| cosign signature, SBOM attestation, SLSA provenance | `publish` job |

`docs/evidence/` holds output from local runs: training, API calls, load test, Ansible idempotency.

## Roadmap

- Enforce signatures at admission with Kyverno `verifyImages`, so the cluster rejects unsigned images
- Capture delayed ground-truth labels to report live MAE next to drift
- Scheduled retraining with an MLflow model registry, promoted through the same canary
- Sealed Secrets or External Secrets Operator for secret management
- Move from ingress-nginx, which is retired upstream, to the Gateway API
- Swap kind for k3s on 3 Raspberry Pis or Proxmox VMs, keeping the same Terraform interface

## Licence

MIT
