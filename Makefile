SHELL := /bin/bash
.DEFAULT_GOAL := help
CLUSTER  ?= homelab
IMAGE    ?= housing-api:dev
ENV      ?= dev
NS       := $(if $(filter prod,$(ENV)),housing,housing-dev)
HTTPS_PORT ?= $(or $(TF_VAR_https_port),443)
HOST     := https://$(NS).localtest.me$(if $(filter-out 443,$(HTTPS_PORT)),:$(HTTPS_PORT))
export KUBECONFIG := $(HOME)/.kube/$(CLUSTER).yaml
# Basic auth for the scripts that reach MLflow through the Gateway.
MLFLOW_AUTH := MLFLOW_TRACKING_USERNAME=admin MLFLOW_TRACKING_PASSWORD="$$(cat $(HOME)/.config/devops-homelab/mlflow-password 2>/dev/null)"
# MLflow backups land here, outside the cluster. kind mounts it into every node.
export BACKUP_DIR ?= $(or $(TF_VAR_backup_dir),$(HOME)/.local/share/devops-homelab/backups)
# The kind lab's Terraform: terraform/kind/cluster, then terraform/kind/platform.
TF_KIND  := terraform/kind

help: ## List targets
	@grep -E '^[a-z-]+:.*##' $(MAKEFILE_LIST) | awk -F':.*## ' '{printf "  \033[36m%-16s\033[0m %s\n", $$1, $$2}'

# ---------- host ----------
provision: ## Install Docker, kubectl, kind, helm, terraform on this host via Ansible
	cd ansible && ansible-galaxy collection install -r requirements.yml && \
	ansible-playbook site.yml -l local --ask-become-pass

provision-wsl: ## WSL2 + Docker Desktop: install the cluster tools, skip Docker Engine, ufw and auto-deploy
	cd ansible && ansible-galaxy collection install -r requirements.yml && \
	ansible-playbook site.yml -l local --ask-become-pass --skip-tags docker,firewall,deploy

# ---------- app ----------
venv: ## Create Python venv with dev deps
	python3 -m venv .venv && .venv/bin/pip install -r app/requirements-dev.txt

test: ## Lint and test the app
	cd app && ruff check . && ruff format --check . && pytest -v

train: ## Train the model locally with the quality gate
	PYTHONPATH=app/src python -m housing.train --data data/raw/housing.csv --out model

run: train ## Run the API on :8000 with the local model
	MODEL_DIR=model PYTHONPATH=app/src uvicorn housing.api:app --reload --port 8000

image: ## Build the container image
	docker build -f app/Dockerfile -t $(IMAGE) .

# ---------- cluster ----------
up: ## Create kind cluster and install the platform with Terraform
	@test -n "$$TF_VAR_grafana_admin_password" || (echo "export TF_VAR_grafana_admin_password first" && exit 1)
	./scripts/sealing_key.sh
	./scripts/lab_ca.sh
	@# The backup Job runs as uid 10001, so the folder must be writable by any user.
	mkdir -p "$(BACKUP_DIR)" && chmod 0777 "$(BACKUP_DIR)"
	@# State from before the cluster/platform split moves into the two stages (once).
	./scripts/tf_split_state.sh
	@# Two stages, two states: the cluster first, then the platform, which reads the
	@# cluster's outputs, so its providers never see an unknown address.
	@# -upgrade: a lock file from before a provider bump (kind 0.6 -> 0.13) would block init.
	terraform -chdir=$(TF_KIND)/cluster init -upgrade -input=false
	TF_VAR_backup_dir="$(BACKUP_DIR)" terraform -chdir=$(TF_KIND)/cluster apply -auto-approve -input=false
	terraform -chdir=$(TF_KIND)/platform init -upgrade -input=false
	terraform -chdir=$(TF_KIND)/platform apply -auto-approve -input=false
	@terraform -chdir=$(TF_KIND)/platform output urls

dev-deploy: image ## Build image, load it into kind, deploy the dev overlay (no registry needed)
	kind load docker-image $(IMAGE) --name $(CLUSTER)
	kubectl apply -k k8s/overlays/dev
	kubectl apply -k monitoring
	kubectl -n housing-dev rollout status deploy/housing-api --timeout=180s

status: ## Show cluster, app and Argo CD state
	kubectl get nodes -o wide
	kubectl -n $(NS) get deploy,po,svc,httproute,hpa
	-kubectl -n $(NS) get rollout,analysisrun 2>/dev/null
	-kubectl -n argocd get applications

smoke: ## Hit the API through the Gateway (ENV=dev|prod)
	./scripts/smoke_test.sh $(HOST)

load: ## Replay 500 real dataset batches against the cluster
	python scripts/load_test.py --url $(HOST) --requests 500 --batch 10 --rps 40

chaos: ## Delete a random API pod and watch Kubernetes heal it
	NS=$(NS) ./scripts/chaos.sh $(HOST)

rollout: ## Watch the prod canary step by step (needs the kubectl-argo-rollouts plugin)
	kubectl argo rollouts -n housing get rollout housing-api --watch

retrain: ## Run the weekly retraining job now and follow its log
	@# kubectl logs gives up at once while the pod is still ContainerCreating (an image pull
	@# on a fresh cluster), so retry until the log stream opens, then wait for the result.
	@job=retrain-manual-$$(date +%s) && kubectl -n mlops create job "$$job" --from=cronjob/housing-retrain && \
	for _ in $$(seq 1 90); do kubectl -n mlops logs -f "job/$$job" 2>/dev/null && break; sleep 2; done; \
	kubectl -n mlops wait --for=condition=complete "job/$$job" --timeout=600s

promote-model: ## Pin the MLflow `candidate` (or VERSION=n) in the prod overlay, then commit to release it
	$(MLFLOW_AUTH) python scripts/promote_model.py $(if $(VERSION),--version $(VERSION))

add-data: ## Publish fresh labelled data (FILE=sales.csv) to MLflow; every retrain then learns from it
	@test -n "$(FILE)" || (echo "usage: make add-data FILE=path/to/labelled.csv" && exit 1)
	$(MLFLOW_AUTH) python scripts/add_labelled_data.py "$(FILE)" --source "$(or $(SOURCE),manual)"

drift-demo: ## Simulate a market shift: fresh labelled batch + 35 min of drifted traffic to prod
	$(MLFLOW_AUTH) python scripts/drift_demo.py --url https://housing.localtest.me$(if $(filter-out 443,$(HTTPS_PORT)),:$(HTTPS_PORT))

retrain-trigger-test: ## Send the retrain trigger the drift alert Alertmanager would send, and show what it did
	./scripts/retrain_trigger_test.sh

mlflow-backup: ## Back up MLflow now (registry + model files) into BACKUP_DIR
	@job=mlflow-backup-manual-$$(date +%s) && kubectl -n mlops create job "$$job" --from=cronjob/mlflow-backup && \
	kubectl -n mlops wait --for=condition=complete "job/$$job" --timeout=300s && \
	kubectl -n mlops logs "job/$$job" && ls -lh "$(BACKUP_DIR)"

mlflow-restore: ## Restore MLflow from the newest backup, or BACKUP=mlflow-<time>.tar.gz
	BACKUP="$(BACKUP)" ./scripts/mlflow_restore.sh

mlflow-password: ## Set or rotate the MLflow UI login: seals it into mlops/ (commit the file)
	./scripts/seal_mlflow_password.sh

verify-image: ## Verify the cosign signature and SLSA provenance of the image prod runs
	@img=ghcr.io/akinpelumiajayi/housing-api@$$(grep -oE 'sha256:[a-f0-9]{64}' k8s/overlays/prod/kustomization.yaml) && \
	echo "Verifying $$img" && \
	cosign verify "$$img" \
	  --certificate-identity-regexp '^https://github.com/akinpelumiajayi/devops-homelab/' \
	  --certificate-oidc-issuer https://token.actions.githubusercontent.com > /dev/null && \
	echo "Signature OK" && \
	gh attestation verify "oci://$$img" --repo akinpelumiajayi/devops-homelab

trust-ca: ## Trust the lab CA in WSL/Linux and the Windows browser store (once per machine)
	./scripts/trust_ca.sh

argocd-password: ## Print the initial Argo CD admin password
	@kubectl -n argocd get secret argocd-initial-admin-secret -o jsonpath='{.data.password}' | base64 -d; echo

down: ## Destroy the cluster, and everything in it with it
	@# Deleting the kind cluster deletes everything inside it, so the platform is not
	@# uninstalled release by release: its state is set aside (kept as .backup) and the
	@# next make up installs it fresh. On EKS the order matters; see docs/eks.md.
	terraform -chdir=$(TF_KIND)/cluster destroy -auto-approve -input=false
	@if [ -f $(TF_KIND)/platform/terraform.tfstate ]; then \
	  mv -f $(TF_KIND)/platform/terraform.tfstate $(TF_KIND)/platform/terraform.tfstate.backup; fi

# ---------- quality ----------
lint: ## Run every linter that CI runs
	terraform -chdir=terraform fmt -check -recursive
	cd ansible && ansible-lint
	yamllint .
	checkov -d . --framework terraform,kubernetes,dockerfile,github_actions --quiet --compact --skip-path k8s/overlays/prod/model.yaml

policy-test: ## Prove the admission policies: CI-signed image allowed, wrong signer and unlisted images denied
	./scripts/policy_test.sh

test-provision: ## Run the playbook twice on clean Ubuntu containers: fresh install, then idempotency
	bash scripts/test_provision.sh ubuntu:24.04
	bash scripts/test_provision.sh ubuntu:22.04

.PHONY: help provision provision-wsl venv test train run image up dev-deploy status smoke load chaos rollout verify-image argocd-password down lint test-provision policy-test retrain promote-model mlflow-password trust-ca mlflow-backup mlflow-restore add-data drift-demo retrain-trigger-test
