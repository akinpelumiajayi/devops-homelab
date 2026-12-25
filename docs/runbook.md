# Runbook

Each alert in `monitoring/prometheus-rules.yaml` links to a section here.

## HousingApiDown

No healthy targets for 2 minutes.

1. `kubectl -n housing get pods -o wide` and look for CrashLoopBackOff or ImagePullBackOff.
2. ImagePullBackOff: check the tag in `k8s/overlays/prod/kustomization.yaml` exists in GHCR and the package is public.
3. CrashLoopBackOff: `kubectl -n housing logs deploy/housing-api --previous`. A missing model file points at a broken image build.
4. Pods running but not ready: `kubectl -n housing describe pod <pod>` and read the probe events.
5. Roll back: `git revert` the last deploy commit and push. Argo CD restores the previous digest. If a canary is still in progress, `kubectl argo rollouts -n housing abort housing-api` sends all traffic back to stable at once.

## HousingApiHighErrorRate

More than 2% of `/predict` calls return 5xx over 5 minutes.

1. Grafana dashboard "Housing API", panel "Request rate by status", find when it started. The log panel below it lists the failing requests; expand one and follow `TraceID` to see where in the request it failed.
2. Match the time against Argo CD history: `kubectl -n argocd get application housing-api -o jsonpath='{.status.history}'`.
3. If it lines up with a deploy, revert. If not, read the logs for stack traces.

## HousingApiSlow

p95 latency above 500 ms for 10 minutes.

1. On the latency panel, click a high exemplar dot to open a slow request's trace. If `model.predict` takes most of the time, it's the model or CPU; if not, look at input size or the network.
2. Check the CPU panel. Pods near their 1 CPU limit mean throttling.
3. `kubectl -n housing get hpa`. If replicas sit at max 6, raise `maxReplicas` or the CPU limit.
4. Large batches cost more. Check request sizes and lower `MAX_BATCH` in the ConfigMap if one client sends 500-row batches in a loop.

## HousingModelQualityBelowGate

A pod serves a model whose held-out test R2, measured at training time, is under 0.75. This is not live accuracy: the API has no ground-truth labels at prediction time. The build gate should make this impossible, so treat it as a pipeline bug.

1. `curl https://housing.localtest.me/model` and read `metrics` and `data_sha256`.
2. Find the image: `kubectl -n housing get deploy housing-api -o jsonpath='{..image}'`. Canary analysis checks this gate too, so a bad model should have been rolled back before it took full traffic.
3. Revert to the last good tag, then fix the gate in CI.

## HousingInputDrift

The live median of `median_income` sits more than half the training interquartile range away from the training median for 30 minutes. The baseline is not hardcoded: each pod exports `training_feature_quantile` from its model metadata, so a retrain moves the baseline with it.

This alert acts on its own: Alertmanager sends it to the `retrain-trigger` service, which starts a retraining Job (`housing-retrain-alert-<time>`) on the base dataset plus every fresh labelled batch in MLflow. At most one such retrain runs every 6 hours. Nothing reaches prod without you.

1. Confirm in Grafana, panel "Input drift". It plots the live median against the training p25, p50 and p75.
2. Decide whether the shift is real (new market, new client) or a bug (units sent in dollars, not tens of thousands).
3. Real shift: check fresh labelled data from the new market is in MLflow (experiment `housing-labelled-data`; add a batch with `make add-data FILE=...`). Without it, the retrain learns nothing new.
4. Follow the retrain: `kubectl -n mlops get jobs -l homelab.dev/retrain-trigger=alert`, then `kubectl -n mlops logs job/<name>`. The MLflow run is tagged `trigger=alert:HousingInputDrift` and lists the batches it used in `data_batches`.
5. If it registered a `candidate`, compare it in MLflow, then `make promote-model` and commit. The canary's model-quality check gates the release.
6. Bug: contact the client and fix the input contract. The automatic retrain is harmless: its candidate simply is not promoted.
7. No retrain started: `kubectl -n mlops logs deploy/retrain-trigger` says why (`busy`, `cooldown`, or an API error), and `make retrain-trigger-test` sends it a test alert.

## HousingRetrainingFailed

A retraining Job in `mlops` failed. Prod is unaffected: it keeps serving the pinned model.

1. Read the log: `kubectl -n mlops logs job/<job_name>`. The last line names the failure.
2. `dataset checksum mismatch`: the source file changed. Check it on purpose, then update `DATA_SHA256` in `mlops/retrain-cronjob.yaml`.
3. `quality gate failed`: the run is in MLflow with tag `quality_gate=failed`. Compare its metrics with the champion in the MLflow UI before changing anything.
4. `registry ... failed`: MLflow is down or unreachable. `kubectl -n mlops get pods,pvc`, then check the `mlflow-allow` NetworkPolicy.

## HousingRetrainingStale

No retraining Job has succeeded in over 8 days, so the CronJob is not running or every run fails.

1. `kubectl -n mlops get cronjob housing-retrain`: check `SUSPEND` is false and `LAST SCHEDULE` is recent.
2. If runs fail, follow HousingRetrainingFailed.
3. Run one now with `make retrain`.

## MlflowBackupFailed

The nightly MLflow backup failed. MLflow itself is unaffected, but the newest archive is now older than a day.

1. `kubectl -n mlops logs job/<job_name>`. The last line names the failure.
2. `integrity check failed`: the live database is damaged. Do not restore over it blindly: stop and compare with the newest good archive in `~/.local/share/devops-homelab/backups/`.
3. `Permission denied` on `/backups`: the folder must be writable by uid 10001. `chmod 0777 ~/.local/share/devops-homelab/backups` (`make up` does this).
4. Pod `Pending` with an unbound claim: `kubectl get pv homelab-backups` and `kubectl -n mlops get pvc mlflow-backups`. Terraform creates the volume; run `make up`.
5. Run one by hand with `make mlflow-backup`.

## MlflowBackupStale

No MLflow backup has succeeded in over 2 days, so the CronJob is not running or every run fails.

1. `kubectl -n mlops get cronjob mlflow-backup`: check `SUSPEND` is false and `LAST SCHEDULE` is recent.
2. If runs fail, follow MlflowBackupFailed.

## EdgeCertificateExpiringSoon

The Gateway certificate expires in under 14 days. cert-manager renews it 30 days ahead, so renewal has been failing for over two weeks.

1. `kubectl -n envoy-gateway-system describe certificate edge-tls` and read the conditions and events.
2. `kubectl -n envoy-gateway-system get certificaterequest` shows each renewal attempt and why it failed.
3. `kubectl get clusterissuer homelab-ca`: if it is not Ready, the `cert-manager/lab-ca` Secret is missing or wrong. `make up` reinstalls it from `~/.config/devops-homelab/ca`.
4. `kubectl -n cert-manager logs deploy/cert-manager --tail=100` for anything else.

## EdgeCertificateNotReady

The Gateway certificate has not been Ready for 15 minutes. Browsers may already see an expired or missing certificate.

1. Same checks as EdgeCertificateExpiringSoon.
2. Force a new issuance: `kubectl -n envoy-gateway-system delete secret edge-tls`. cert-manager issues a fresh one within a minute and Envoy picks it up without a restart.

## Routine tasks

| Task | Command |
|---|---|
| Cluster health | `make status` |
| Restart the API | `kubectl -n housing rollout restart deploy/housing-api` |
| Force an Argo CD sync | `kubectl -n argocd patch application housing-api --type merge -p '{"operation":{"sync":{}}}'` |
| Rotate Grafana password | Set a new `TF_VAR_grafana_admin_password`, then `make up` |
| Rotate the MLflow login | `make mlflow-password`, then commit and push `mlops/mlflow-basic-auth.sealed.yaml` |
| Back up the sealing key and lab CA | `tar czf ~/homelab-keys.tgz -C ~/.config devops-homelab`, then store the file somewhere safe: without the sealing key, every SealedSecret must be resealed |
| Trust the lab CA on a new machine | `make trust-ca`, then restart the browser |
| Check the Gateway certificate | `kubectl -n envoy-gateway-system get certificate edge-tls` |
| Logs for one request | Grafana, Explore, Loki: `{app="housing-api"} \| json \| trace_id="<id>"` |
| Watch the prod canary | `make rollout` |
| Abort a canary by hand | `kubectl argo rollouts -n housing abort housing-api` |
| Verify the prod image | `make verify-image` |
| Retrain now | `make retrain` |
| Add fresh labelled data | `make add-data FILE=sales.csv SOURCE=<where from>` |
| Test the drift trigger | `make retrain-trigger-test` (sends the alert Alertmanager would) |
| Back up MLflow now | `make mlflow-backup` |
| Restore MLflow | `make mlflow-restore` (newest) or `make mlflow-restore BACKUP=<file>`; the replaced data stays in `pre-restore/` |
| Promote the latest candidate model | `make promote-model`, then commit and push `k8s/overlays/prod/model.yaml` |
| Roll back to an earlier model | `make promote-model VERSION=<n>`, then commit and push |
| Go back to the model in the image | Empty `MODEL_URI` and `MODEL_SHA256` in `k8s/overlays/prod/model.yaml`, commit, push |
| Upgrade a platform chart | Bump the version in `terraform/modules/platform/main.tf`, then `make up` |
| Rebuild from zero | `make down && make up` |
| Change only the platform | `terraform -chdir=terraform/kind/platform plan`, then `apply`. Never touches the cluster |
| Replace the cluster (new node image, backup folder) | `make up`: the cluster stage replaces the cluster, then the platform stage reinstalls into the new one |
| Coming from the single-root layout | `make up` moves `terraform/terraform.tfstate` into the two stages once (`scripts/tf_split_state.sh`) and keeps the old file as `.pre-split`. The cluster stage plans no changes. The platform stage plans one in-place update, of the `edge` release, because its local chart path is now `../../modules/...`. The chart and values are identical, so Helm only records revision 2 |
