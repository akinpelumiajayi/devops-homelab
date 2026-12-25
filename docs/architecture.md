# Architecture and design decisions

## Layers

| Layer | Tool | Owns |
|---|---|---|
| Host | Ansible | OS packages, kernel limits, firewall, SSH hardening, Docker, CLI tools |
| Cluster | Terraform stage 1 (`terraform/kind/cluster`), kind provider | 1 control-plane node, 2 workers, host ports 80 and 443 |
| Platform | Terraform stage 2 (`terraform/kind/platform`), Helm provider | Envoy Gateway (Gateway API), cert-manager, metrics-server, kube-prometheus-stack, Loki, Tempo, Alloy, Argo CD, Argo Rollouts, Kyverno, Sealed Secrets |
| Delivery | Argo CD | Syncs `k8s/overlays/prod`, `monitoring/`, `mlops/` and `platform/policies/` from Git |
| Pipeline | GitHub Actions | Test, lint, build, scan, e2e on kind, push, sign, attest, pin digest |
| Workload | FastAPI and scikit-learn | Price predictions with metrics |

Each layer has one owner. Terraform never touches the app. Argo CD never touches the platform. This split keeps blast radius small: a bad app commit never breaks Grafana, and a Terraform change never redeploys the API.

## Request path

1. A client calls `https://housing.localtest.me/predict`. The name resolves to 127.0.0.1.
2. Docker forwards host port 443 to the kind control-plane container.
3. Envoy, the data plane of the lab's Gateway API `Gateway`, binds node port 443 on the control-plane node, terminates TLS with the `*.localtest.me` certificate cert-manager issued, and matches the `housing-api` HTTPRoute by host name. A plain `http://` request on port 80 only gets a 301 to `https://`. A BackendTrafficPolicy rate-limits the route to 50 req/s and retries requests that hit a pod as it goes away.
4. The Service load-balances across 2 to 6 pods. The HPA scales on 70% CPU.
5. The pod validates input with Pydantic, scores with the model in memory, and records metrics. Each request is a trace in Tempo, with a `model.predict` child span. Its JSON log line, shipped to Loki by Alloy, carries the same trace ID, and so does its latency exemplar. See `observability.md`.

## Deploy path

1. A merge to `main` triggers `ci.yml`.
2. Jobs `app` and `iac` run in parallel. Either failing stops the pipeline.
3. Job `build` builds with BuildKit. The Dockerfile trains the model and enforces the R2 gate, so a weak model fails the build. The container gets a smoke test, then a Trivy scan that fails on fixable HIGH or CRITICAL CVEs. The image is saved as a tarball artifact.
4. Job `e2e` creates a 3-node kind cluster with Envoy Gateway and the same edge chart Terraform installs, loads that tarball, deploys the dev overlay under the `restricted` Pod Security Standard, and runs the smoke test, a 5,000-row load test and a pod-kill chaos test through the Gateway, then proves the admission policies.
5. Job `publish` pushes the same tarball to GHCR, signs it with cosign (keyless, GitHub OIDC), attaches an SPDX SBOM as a signed attestation and records SLSA build provenance. The bytes that ship are the bytes that were tested.
6. Job `gitops` writes the image digest, not a tag, into the prod overlay and commits.
7. Argo CD syncs the commit. Argo Rollouts runs a canary: 20% of traffic plus synthetic load, Prometheus analysis of error ratio, p95 latency and model R2, then 50%, then 100%. A failed check rolls back on its own. See `progressive-delivery.md`.

## Decisions

kind over k3s or VMs. kind runs anywhere Docker runs, starts in about 60 seconds and costs nothing. The platform module only needs a Kubernetes endpoint, so the cluster underneath is swappable: `terraform/eks` runs the same module on EKS Auto Mode, changing only the entry point (an NLB instead of a host port) and the storage class. See `eks.md`.

Kustomize for the app, Helm for third-party software. Helm suits packaged software with many knobs. Kustomize keeps app manifests plain and readable, and Argo CD supports both natively.

Digest, not tag, in Git. Tags can be moved; a digest cannot. The prod overlay names the exact signed bytes, and `make verify-image` checks the signature and provenance of whatever prod runs.

Canary in prod only. Dev and the CI cluster use the plain Deployment, so they need no extra controller. Prod reuses the same pod template through `workloadRef`, so the canary tests exactly what dev ran.

Model baked into the image, registry optional. By default the image is the unit of release: one SHA maps to one model, one dataset checksum and one code version, and rollback restores all three together. Retrained models come from the MLflow registry instead, pinned in Git by version and SHA-256 and released as a canary, so they keep the same properties: immutable, reviewed, revertible. See `mlops.md`.

Admission control in two layers. Kyverno verifies the cosign signature and SBOM attestation of every housing-api image, so only bytes built by `ci.yml` on `main` start. It only inspects images that claim to be housing-api, so a native ValidatingAdmissionPolicy covers the rest: in prod, every container must be that image by digest or a pinned allowlist entry. The native policy runs in the API server and holds even when Kyverno is down. Kyverno uses its CEL-based `ImageValidatingPolicy`, since the older `ClusterPolicy` is deprecated as of Kyverno 1.20.

Gateway API over Ingress. ingress-nginx was retired upstream in March 2026, and Ingress has no portable way to split traffic. With Gateway API the canary is plain HTTPRoute weights, which Argo Rollouts sets through its Gateway API plugin. Envoy Gateway is the implementation: it adds rate limiting and retries through its own policy CRDs, and its chart ships the Gateway API CRDs. The platform UIs get their HTTPRoutes from a small local chart (`terraform/modules/platform/charts/edge`), which also holds the `hostPort` (kind) or `LoadBalancer` (cloud) switch.

TLS at the Gateway, from a lab CA you trust once. cert-manager issues one wildcard certificate for `*.localtest.me` and renews it 30 days before expiry; Envoy terminates TLS for every route, and the http listener serves nothing but a redirect, so no login crosses the wire in clear. Public CAs cannot sign `localtest.me`, so the issuer is a CA that `scripts/lab_ca.sh` creates once outside the repo. Like the sealing key, Terraform installs the same CA in every cluster, so a rebuilt lab stays trusted. The CA is name-constrained to the lab domain, so even on a machine that trusts it, it cannot vouch for any other site. Apps behind Envoy (Argo CD, Grafana, MLflow) speak plain HTTP to Envoy over the cluster network; only Envoy is exposed outside it. On EKS with a real domain, the same Gateway listener would take a Let's Encrypt certificate instead. See `secrets.md`.

Secrets in Git, encrypted. Sealed Secrets keeps the repo the single source of truth without putting plaintext credentials in it. The sealing key is created once outside the repo and installed by Terraform as the active key, so `make down && make up` does not orphan the SealedSecrets in Git. See `secrets.md`.

Drift starts a retrain; a person ships it. The input-drift alert is routed by Alertmanager to a small trigger service that creates a Job from the retrain CronJob, with a cooldown so a flapping alert cannot start a retraining storm. The retrain learns from fresh labelled batches stored in MLflow, versioned and hash-checked like the model. Promotion stays a reviewed Git commit and a canary: drift says the inputs moved, not that the new model is better. See `mlops.md`.

Backups where the cluster is not. The one piece of state the lab cannot rebuild from Git is MLflow's registry and model files. A nightly CronJob takes a consistent SQLite copy (the online backup API, not a file copy) and the artifacts, and writes them to a folder on the host that kind mounts into every node, so the backups outlive `make down`. Restores are a make target, and CI runs backup, data loss and restore on every commit. Velero would be the tool for whole-cluster backups on EKS; here it would add two components to protect one 5 GiB volume. See `mlops.md`.

Terraform in two stages, cluster then platform. Each stage is its own root with its own state. The platform stage reads the cluster stage's outputs through `terraform_remote_state`, so its Kubernetes and Helm providers are always configured with a cluster that already exists. In a single root, replacing the cluster left the API address unknown at plan time, and the providers silently fell back to localhost. The split also narrows blast radius: a platform change can never plan a cluster replacement. The kind lab keeps both states as local files, which suits a single-operator lab that costs nothing. On EKS the state lives in S3, created by a small bootstrap stage: encrypted with its own KMS key, versioned, locked during applies with `use_lockfile`, and reachable by CI and teammates. See `eks.md`.

localtest.me for DNS. A public wildcard record pointing at 127.0.0.1 removes `/etc/hosts` edits.

## Metrics catalogue

| Metric | Type | Use |
|---|---|---|
| `http_requests_total{method,path,status}` | counter | Traffic and error ratio |
| `http_request_duration_seconds` | histogram | Latency SLO |
| `predictions_total` | counter | Business throughput, rows scored |
| `predicted_house_value_usd` | histogram | Output distribution, catches a broken model |
| `input_median_income` | histogram | Input drift signal |
| `model_test_r2` | gauge | Held-out test R2 measured at training time. Not live accuracy, which needs ground-truth labels |
| `training_feature_quantile{feature,quantile}` | gauge | Training-set quartiles from model metadata, the drift baseline |
| `model_info{version,algorithm,data_sha256,source}` | gauge | Which model runs where, and whether it came from the image or a registry version |
