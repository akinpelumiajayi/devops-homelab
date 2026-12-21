<div align="center">

# DevOps Homelab

**A production-style platform for an ML API, running on one machine.**<br>
Ansible → Terraform → Kubernetes → GitOps → canary releases with automatic rollback, plus full observability and a signed supply chain.

[![ci](https://github.com/akinpelumiajayi/devops-homelab/actions/workflows/ci.yml/badge.svg)](https://github.com/akinpelumiajayi/devops-homelab/actions/workflows/ci.yml)
![Kubernetes](https://img.shields.io/badge/Kubernetes-1.35-326CE5?logo=kubernetes&logoColor=white)
![Terraform](https://img.shields.io/badge/Terraform-IaC-844FBA?logo=terraform&logoColor=white)
![Ansible](https://img.shields.io/badge/Ansible-config-EE0000?logo=ansible&logoColor=white)
![Argo CD](https://img.shields.io/badge/Argo_CD-GitOps-EF7B4D?logo=argo&logoColor=white)
![Python](https://img.shields.io/badge/Python-3.12-3776AB?logo=python&logoColor=white)
![cosign](https://img.shields.io/badge/cosign-signed-2E7D32?logo=sigstore&logoColor=white)
![EKS](https://img.shields.io/badge/AWS-EKS_Auto_Mode-FF9900?logo=amazonwebservices&logoColor=white)
![licence](https://img.shields.io/badge/licence-MIT-blue)

[See it running](#see-it-running) · [Architecture](#architecture) · [Quick start](#quick-start) · [Make it yours](#make-it-yours) · [Docs](#documentation)

</div>

<!-- Demo recording: save it as docs/img/demo.gif (under 10 MB), then uncomment.
<p align="center"><img src="docs/img/demo.gif" alt="Smoke test, chaos test and Grafana under load" width="900"></p>
-->

Most portfolio projects stop at "it deploys". This one keeps going. Every commit is tested on a real 3-node cluster, scanned, signed and released as a canary that Prometheus is allowed to reject. The workload is a real ML service, a house-price model trained on the 1990 California Census (20,640 rows), so the platform has real behaviour to watch, including input drift.

Everything runs on one Ubuntu machine or WSL2 with **no cloud account and no cost**, and `make down` removes all of it. The same platform also deploys to **Amazon EKS** from `terraform/eks`, reusing the platform module unchanged.

## At a glance

| | |
|---|---|
| **Commit to production** | About 9 minutes of CI (test → scan → e2e on kind → sign → pin digest), then Argo CD starts the canary |
| **Release safety** | Canary at 20% → 50% → 100%, gated by error ratio, p95 latency and model quality |
| **Resilience** | Pod-kill chaos test under traffic on every commit; zero failed requests is the pass bar |
| **Load (local run)** | 500 requests, 5,000 rows scored, 0 errors, p50 26 ms, p95 under 50 ms once warm |
| **Cloud** | EKS Auto Mode variant behind an NLB, same platform module; validated in CI, costed in [`docs/eks.md`](docs/eks.md) |
| **Model** | R2 0.838 on held-out data, MAE $30.6K against $87.4K for a naive baseline. Retrained weekly into an MLflow registry; promotion is a Git commit pinning version + SHA-256 |
| **Observability** | Metrics, logs and traces linked by trace ID; 5 SLO and ML alerts with runbooks |
| **Supply chain** | Keyless cosign signature, SPDX SBOM, SLSA provenance, enforced at admission by Kyverno: unsigned images never start |

## See it running

These screenshots come from a live run of this repo, not mock-ups.

### Delivery: CI, GitOps and canary

<table>
  <tr>
    <td width="50%"><img src="docs/img/ci-pipeline.png" alt="Eight green CI jobs from lint to digest pin"><br><sub><b>CI/CD.</b> Eight jobs, from lint and Ansible on clean Ubuntu to a signed image pinned in Git.</sub></td>
    <td width="50%"><img src="docs/img/e2e-summary.png" alt="End-to-end job steps on kind"><br><sub><b>E2E on every commit.</b> A real kind cluster runs smoke, load, rate-limit and chaos tests, then checks the sealed MLflow login, a retrain served from the registry, and the Kyverno signature policy.</sub></td>
  </tr>
  <tr>
    <td><img src="docs/img/rollout-canary.png" alt="Argo Rollouts canary at 20 percent with analysis running"><br><sub><b>Canary in progress.</b> 20% of traffic on the new revision, set through HTTPRoute weights, while the analysis runs.</sub></td>
    <td><img src="docs/img/rollout-promoted.png" alt="Rollout promoted to 100 percent after successful analysis"><br><sub><b>Promoted.</b> The analysis passed, the canary became stable, and the old ReplicaSet scaled down.</sub></td>
  </tr>
  <tr>
    <td><img src="docs/img/argocd-apps.png" alt="Argo CD apps Synced and Healthy"><br><sub><b>GitOps.</b> Argo CD keeps four apps in sync with <code>main</code>: the prod API, monitoring config, MLflow and retraining, and the admission policies.</sub></td>
    <td><img src="docs/img/argocd-tree.png" alt="Argo CD resource tree for housing-api"><br><sub><b>What Argo CD manages.</b> Rollout, AnalysisTemplate, HTTPRoute, rate-limit policy, PodMonitor, network policies and pods, all Healthy.</sub></td>
  </tr>
</table>

### Observability: metrics, logs and traces

<table>
  <tr>
    <td colspan="2"><img src="docs/img/grafana.png" alt="Grafana dashboard with request rate, latency, predictions, drift and CPU"><br><sub><b>Service and model health.</b> Throughput, latency, predicted prices, and live input drift against the training quartiles.</sub></td>
  </tr>
  <tr>
    <td width="50%"><img src="docs/img/logs-to-trace.png" alt="Loki log line linked to its Tempo trace"><br><sub><b>Log → trace in one click.</b> A JSON log line opens its trace, showing the <code>model.predict</code> span.</sub></td>
    <td width="50%"><img src="docs/img/service-graph.png" alt="Tempo service graph"><br><sub><b>Service graph.</b> Built from spans: rate and p90 for <code>POST /predict</code>.</sub></td>
  </tr>
</table>

### MLOps: model registry

<table>
  <tr>
    <td><img src="docs/img/mlflow.png" alt="MLflow model registry with housing-price version 1"><br><sub><b>MLflow registry.</b> The weekly retraining job registers each model that passes the quality gate, tagged with its R2, scikit-learn version and SHA-256. <code>make promote-model</code> pins a version and its hash in Git, and it ships as a canary.</sub></td>
  </tr>
</table>

### Security and alerting

<table>
  <tr>
    <td width="50%"><img src="docs/img/cosign-verify.png" alt="cosign and SLSA provenance verification output"><br><sub><b><code>make verify-image</code>.</b> The image prod runs is signed and has SLSA provenance tied to this repo's workflow.</sub></td>
    <td width="50%"><img src="docs/img/alerts.png" alt="Prometheus alert rules for the housing API"><br><sub><b>SLO and ML alerts.</b> API down, error rate, latency, model quality gate and input drift.</sub></td>
  </tr>
</table>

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
      ro -->|HTTPRoute weights| gw
      gw[Envoy Gateway<br/>Gateway API] --> api
      prom[Prometheus] -->|scrape /metrics + exemplars| api
      api -->|OTLP spans| tempo[Tempo]
      alloy[Alloy] -->|pod logs| loki[Loki]
      prom --> graf[Grafana]
      loki --> graf
      tempo --> graf
      cron[CronJob retrain] -->|runs, versions| mlflow[(MLflow registry)]
      api -->|pinned version + sha256| mlflow
      prom --> am[Alertmanager]
    end
  end

  repo --> argo
  ghcr --> api
  user[You] -->|housing.localtest.me| gw
```

| Layer | Tooling | What it shows |
|---|---|---|
| Host | Ansible: 5 roles, production lint profile, idempotency tested in CI on Ubuntu 22.04 and 24.04 | Configuration management and hardening (ufw, sshd) |
| Infrastructure | Terraform: `kind-cluster` and `platform` modules, plus an EKS root (VPC + EKS Auto Mode) reusing the same platform module | IaC with reusable modules: one platform, two clusters |
| Workload | Kustomize base with dev and prod overlays, HPA, PDB, NetworkPolicy, restricted Pod Security | Production-grade Kubernetes manifests |
| Delivery | GitHub Actions → GHCR → Argo CD → Argo Rollouts | GitOps and progressive delivery |
| Observability | Prometheus, Alertmanager, Grafana, Loki + Alloy, Tempo + OpenTelemetry | The three signals, correlated |
| Supply chain | Trivy, cosign keyless, SPDX SBOM, SLSA provenance, Kyverno + ValidatingAdmissionPolicy, Dependabot | Image provenance from commit to cluster, enforced at admission |
| ML | Data checksum, schema validation, R2 quality gate, drift metrics, MLflow registry, weekly retraining CronJob | MLOps guardrails, and model promotion through the same canary as code |

The reasoning behind each choice is in [`docs/architecture.md`](docs/architecture.md).

## CI/CD pipeline

```mermaid
flowchart LR
  app[app<br/>ruff, pytest, train + R2 gate] --> build
  iac[iac<br/>terraform, tflint, ansible-lint,<br/>yamllint, kubeconform, checkov] --> build
  build[build<br/>image, smoke test, Trivy] --> e2e[e2e<br/>kind + Envoy Gateway,<br/>smoke, load, rate limit, chaos,<br/>admission policies]
  e2e --> publish[publish<br/>push, cosign sign,<br/>SBOM, SLSA provenance]
  publish --> gitops[gitops<br/>pin digest in prod overlay]
  provision[provision<br/>Ansible on clean Ubuntu 22.04 + 24.04,<br/>fresh install then changed=0]
```

- **Pull requests** run everything up to `e2e`. Only `main` publishes.
- **The tested image is the image that ships.** The tarball that passed the scan and the e2e run is the one pushed and signed.
- **Prod runs a digest, never a tag.** CI writes the digest into `k8s/overlays/prod`, so every deploy is a Git commit and a rollback is `git revert`.
- **Provisioning is tested, not just linted.** On every commit, the playbook runs twice on clean Ubuntu 22.04 and 24.04 containers. The first run must succeed and the second must change nothing. Run it locally with `make test-provision`.
- **Fresh security patches.** The image's `apt-get upgrade` layer rebuilds daily, so cached layers can't hide fixed CVEs.
- **Dependencies stay current.** Every third-party action is pinned to a commit SHA. Dependabot updates pins, Python packages, the base image digest and Terraform providers.

## Quick start

**You need:** Ubuntu 22.04 or 24.04 (bare metal, VM, or WSL2), 8 GB RAM (10 GB recommended), 4 CPUs.

<details open>
<summary><b>Ubuntu (bare metal or VM)</b></summary>

```bash
git clone https://github.com/akinpelumiajayi/devops-homelab.git && cd devops-homelab
sudo apt update && sudo apt install -y make python3-venv ansible   # 24.04
# 22.04: apt's Ansible is too old, use pip instead:
#   sudo apt install -y make python3-venv python3-pip && python3 -m pip install --user ansible-core

make provision                     # Docker, kubectl, kind, helm, terraform, cosign, rollouts plugin, ufw
# log out and back in so your user picks up the docker group

export TF_VAR_grafana_admin_password='change-me'
make up                            # 3-node cluster + full platform (10-15 min)
make trust-ca                      # trust the lab CA once, for the https:// padlock
make venv && source .venv/bin/activate
make dev-deploy                    # build, load into kind, deploy to housing-dev
make smoke                         # 4 end-to-end checks through the Gateway
```

Or in one line: `curl -sL https://raw.githubusercontent.com/akinpelumiajayi/devops-homelab/main/scripts/bootstrap.sh | bash`

</details>

<details>
<summary><b>Windows with WSL2 and Docker Desktop</b></summary>

1. Give WSL enough memory in `%UserProfile%\.wslconfig`, then run `wsl --shutdown`:
   ```ini
   [wsl2]
   memory=10GB
   processors=4
   ```
2. Docker Desktop → Settings → Resources → WSL integration → enable your Ubuntu distro.
3. Clone the repo **inside the Linux filesystem** (`~/`), not under `/mnt/c`. Ansible ignores `ansible.cfg` in world-writable directories.
4. Run the Ubuntu steps above, using `make provision-wsl` instead of `make provision`. It skips Docker Engine and ufw, because Docker Desktop provides Docker.

</details>

<details>
<summary><b>Amazon EKS (costs money, about $6–8 a day)</b></summary>

```bash
cd terraform/eks
cp terraform.tfvars.example terraform.tfvars   # your IP for the API, and a DNS zone you control
export TF_VAR_grafana_admin_password='change-me'
../../scripts/sealing_key.sh                    # same sealing key as the kind lab
terraform init && terraform plan -out eks.plan && terraform apply eks.plan
```

Same platform module, Envoy behind an NLB, EKS Auto Mode for nodes and storage. DNS, costs and teardown are in [`docs/eks.md`](docs/eks.md).

</details>

### Explore it

`*.localtest.me` resolves to 127.0.0.1, so no DNS setup is needed. Everything is served over HTTPS with a certificate cert-manager issues from the lab CA; `http://` redirects to `https://`.

| Service | URL | Login |
|---|---|---|
| API docs, dev | https://housing-dev.localtest.me/docs | none |
| API docs, prod (Argo CD) | https://housing.localtest.me/docs | none |
| MLflow (runs, model registry) | https://mlflow.localtest.me | `admin` / `cat ~/.config/devops-homelab/mlflow-password` |
| Grafana | https://grafana.localtest.me | `admin` / your `TF_VAR_grafana_admin_password` |
| Prometheus | https://prometheus.localtest.me | none |
| Argo CD | https://argocd.localtest.me | `admin` / `make argocd-password` |
| Argo Rollouts (read-only) | https://rollouts.localtest.me | none |

### Things to try

| Command | What happens |
|---|---|
| `make load` | Replays 5,000 real dataset rows. Watch the Grafana dashboard react |
| `make chaos` | Kills a random pod under traffic and counts failed requests (target: 0) |
| `make smoke ENV=prod` | Runs the same checks against the Argo CD-managed canary deployment |
| `make rollout` | Watches a canary step through 20% → 50% → 100% live |
| `make verify-image` | Verifies the signature and provenance of the exact digest prod runs |
| `make retrain` | Runs the weekly retraining job now: train, gate, log to MLflow, register a candidate |
| `make promote-model` | Pins the candidate's version and SHA-256 in the prod overlay; commit it to release the model as a canary |
| `make mlflow-password` | Rotates the MLflow login: a new random password, sealed into `mlops/` for Git |
| `make drift-demo` | Simulates a market shift: a fresh labelled batch in MLflow plus drifted traffic. The drift alert then starts a retrain that learns from the batch |
| `make mlflow-backup` / `make mlflow-restore` | Backs up the MLflow registry and model files to a folder outside the cluster, or restores the newest backup |
| `make policy-test` | Proves admission control: the CI-signed image is admitted, a wrong signer or unlisted image is refused |
| `make status` | Shows nodes, workloads, HPA, rollouts and Argo CD apps in one view |
| `make down` | Removes everything |

Run `make help` for the full list.

## Progressive delivery

Prod releases must pass four Prometheus-backed checks before they reach all users:

| Check | Pass condition |
|---|---|
| Synthetic traffic | A Job sends requests to the canary for 2.5 minutes; at most 2% fail |
| Error ratio | Canary 5xx share at or below 2% |
| p95 latency | Canary p95 on `/predict` at or below 500 ms |
| Model quality | The canary's model meets the R2 gate (≥ 0.75) |

**See a rollback happen.** The API has a fault switch, `CHAOS_ERROR_RATE`. Ship a canary with it set to `0.3` and Argo Rollouts aborts the release on its own, sending 100% of traffic back to stable. The walkthrough is in [`docs/progressive-delivery.md`](docs/progressive-delivery.md).

## The ML service

| Endpoint | Purpose |
|---|---|
| `POST /predict` | Scores 1 to 500 houses per call |
| `GET /model` | Returns version, metrics, data checksum, training quartiles and training time |
| `GET /health/live`, `/health/ready` | Kubernetes probes |
| `GET /metrics` | Prometheus metrics, with trace exemplars |

The pipeline guards quality at every step:

1. **Data integrity.** `data/fetch_data.py` checks the dataset's SHA-256, so training data never changes silently.
2. **Schema validation.** `housing/data.py` checks columns, row count, categories, coordinate bounds and null share.
3. **Quality gate.** `housing/train.py` fails the Docker build if test R2 drops below 0.75.
4. **Drift detection.** The API exports the training quartiles as metrics. Prometheus alerts when the live median of `median_income` moves more than half an IQR from the training median. The baseline comes from the model, so a retrain moves it automatically.
5. **Retraining and registry.** A weekly CronJob retrains with the same signed image, logs the run to MLflow and registers the version. `make promote-model` pins a version and its SHA-256 in Git; the API refuses to start on a hash mismatch, and the change ships as a canary with the model-quality check. See [`docs/mlops.md`](docs/mlops.md).

| Metric | Model | Naive baseline |
|---|---|---|
| R2 | **0.838** | 0 |
| MAE | **$30,575** | $87,404 |
| RMSE | **$46,020** | n/a |

## Security

**Supply chain**
- Images are signed with cosign using GitHub OIDC: no long-lived key exists to leak.
- An SPDX SBOM is attached as a signed attestation, and SLSA build provenance is recorded.
- Trivy blocks any image with a fixable HIGH or CRITICAL CVE, and results go to GitHub code scanning.
- `make verify-image` proves exactly what prod runs and where it was built.
- **The cluster enforces it.** A Kyverno `ImageValidatingPolicy` refuses any housing-api image not signed by this repo's `ci.yml` on `main`, or missing its signed SBOM. A native `ValidatingAdmissionPolicy` allows only that image, by digest, plus a pinned allowlist in prod, so an unsigned image can't run under another name. CI proves both on every commit (`scripts/policy_test.sh`).

**Runtime**
- Containers run as UID 10001 with a read-only root filesystem, no privilege escalation and all capabilities dropped.
- The app namespaces enforce the `restricted` Pod Security Standard, and the e2e job proves the pods pass it.
- A default-deny NetworkPolicy allows only the Gateway's Envoy proxies, Prometheus and the canary analysis Job.
- Envoy rate-limits the API route to 50 req/s (excess gets 429), and e2e checks that a burst gets shed.
- Secrets enter Git only encrypted: Sealed Secrets, decrypted in-cluster by a key that lives outside the repo and survives cluster rebuilds. The MLflow UI login is one, enforced by an Envoy Gateway `SecurityPolicy`. Grafana's password stays a sensitive Terraform variable. See [`docs/secrets.md`](docs/secrets.md).

## Make it yours

Fork the repo, then point it at your GitHub account:

```bash
grep -rl akinpelumiajayi --exclude-dir=.git . | xargs sed -i 's/akinpelumiajayi/<your-github-user>/g'
git commit -am "chore: point the project at my fork" && git push
```

Then:
1. Let the first CI run on `main` finish. It publishes your signed image to GHCR.
2. Make the package public: GitHub → Packages → `housing-api` → Package settings → Change visibility. kind can then pull it without a secret.
3. Run `make up`. Argo CD watches **your** repo from then on.
4. Reseal the committed secrets for your own key, which `make up` created: copy its certificate into `platform/sealed-secrets/pub-cert.pem`, run `make mlflow-password`, and commit both files ([`docs/secrets.md`](docs/secrets.md#forking-this-repo)).

Good next experiments: change the canary steps in `k8s/overlays/prod/rollout.yaml`, add an alert to `monitoring/prometheus-rules.yaml`, or swap the model in `app/src/housing/train.py` and watch the quality gate judge it.

## Troubleshooting

| Symptom | Fix |
|---|---|
| `*.localtest.me` doesn't load | Something else holds port 80 or 443. Check with `sudo ss -ltnp \| grep -E ':(80\|443) '` (Linux) or `netstat -ano \| findstr ":80 :443"` (Windows). Or move the lab: `export TF_VAR_http_port=8080 TF_VAR_https_port=8443` before `make up`, then browse `https://grafana.localtest.me:8443` |
| Browser says "Your connection is not private" | The lab CA isn't trusted yet: run `make trust-ca`, then restart the browser. Firefox needs the CA imported in its own settings ([`docs/secrets.md`](docs/secrets.md#tls-the-lab-ca)) |
| Pods stuck `Pending` | Not enough memory. Give the VM or WSL 10 GB |
| Prod pods show `ImagePullBackOff` | The GHCR package is still private |
| `permission denied ... docker.sock` | Log out and back in after `make provision` |
| `unknown command "attestation" for "gh"` | Ubuntu's `gh` package is too old. Install gh ≥ 2.49 from [cli.github.com](https://github.com/cli/cli/blob/trunk/docs/install_linux.md) |
| `export TF_VAR_grafana_admin_password first` | Set the variable in the current shell before `make up` or `make down` |

More operational detail, including what to do when each alert fires, is in [`docs/runbook.md`](docs/runbook.md).

## Repository layout

```
app/            FastAPI service, training pipeline, 20 tests, Dockerfile
data/           Real dataset plus a fetch script pinned by SHA-256
terraform/      kind lab root, EKS root (terraform/eks), and the shared platform module (Envoy Gateway, monitoring, Argo CD, Rollouts, Kyverno, Sealed Secrets)
ansible/        Host roles: common, firewall, docker, k8s_tools, homelab
k8s/            Kustomize base, dev overlay (Deployment) and prod overlay (canary Rollout, owned by Argo CD)
monitoring/     PrometheusRule alerts and Grafana dashboard
mlops/          MLflow tracking server + registry, weekly retraining CronJob
platform/       Cluster-wide config: admission policies (Argo CD), Sealed Secrets public certificate
.github/        CI/CD pipeline, e2e kind config, Dependabot
scripts/        bootstrap, smoke, load, chaos and policy tests, model promotion
docs/           Design docs, runbook, screenshots and captured evidence
```

## Documentation

| Doc | Read it for |
|---|---|
| [`architecture.md`](docs/architecture.md) | Design decisions and trade-offs |
| [`progressive-delivery.md`](docs/progressive-delivery.md) | How the canary works, and how to trigger a rollback |
| [`mlops.md`](docs/mlops.md) | Scheduled retraining, the MLflow registry, and how a model is promoted and rolled back |
| [`secrets.md`](docs/secrets.md) | Sealed Secrets: key handling, rotation, and what a fork must reseal |
| [`eks.md`](docs/eks.md) | The same platform on Amazon EKS: what changes, cost, bring-up and teardown |
| [`observability.md`](docs/observability.md) | How metrics, logs and traces link together |
| [`runbook.md`](docs/runbook.md) | What to do when each alert fires |
| [`evidence/`](docs/evidence) | Raw output from tests, training, load runs and Ansible idempotency |

## Roadmap

- [x] Enforce signatures at admission with Kyverno
- [ ] Capture delayed ground-truth labels to report live MAE next to drift
- [x] Scheduled retraining with an MLflow model registry, promoted through the same canary
- [x] Secrets in Git, encrypted with Sealed Secrets (External Secrets Operator would follow on a cloud with a secret manager)
- [x] Gateway API (Envoy Gateway) in place of ingress-nginx, which is retired upstream
- [x] The same platform on a managed cloud cluster (EKS Auto Mode)
- [ ] k3s on Raspberry Pis or Proxmox VMs behind the same Terraform interface

## Licence

[MIT](LICENSE). Fork it, break it, learn from it. If it helped you, a ⭐ helps others find it.
