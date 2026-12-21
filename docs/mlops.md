# MLOps: retraining on schedule and on drift, and the model registry

The model ships two ways. By default it is baked into the image at build time, so one
image digest names one model. Once you promote a retrained model, prod serves a
version from the MLflow registry instead, pinned in Git by version **and** SHA-256, so it
is just as immutable as the image digest.

```mermaid
flowchart LR
  drift[HousingInputDrift alert] -->|Alertmanager webhook| trig[retrain-trigger<br/>cooldown 6h]
  trig -->|create Job from| cron
  cron[CronJob housing-retrain<br/>weekly, same signed image as prod] -->|fetch + verify SHA-256| data[(dataset)]
  cron -->|fresh labelled batches,<br/>hash-checked| mlflow
  cron -->|train, R2 gate| cron
  cron -->|run: params, metrics, artifacts| mlflow[(MLflow<br/>tracking + registry)]
  cron -->|register version,<br/>alias candidate if >= champion| mlflow
  you[make promote-model] -->|read candidate| mlflow
  you -->|pin version + sha256| git[(k8s/overlays/prod/model.yaml)]
  git --> argo[Argo CD] --> ro[Argo Rollouts canary<br/>model-quality check]
  ro --> api[housing-api pods]
  api -->|download pinned version,<br/>refuse on hash mismatch| mlflow
```

## The pieces

| Piece | Where | What it does |
|---|---|---|
| MLflow 3 | `mlops/mlflow.yaml` | Tracking server and model registry. SQLite and artifacts on one volume, served over HTTP (`--serve-artifacts`), so clients need no S3 or database driver |
| Retraining | `mlops/retrain-cronjob.yaml`, `app/src/housing/retrain.py` | Sundays 03:00 UTC. Fetches the dataset and checks its SHA-256, trains, applies the R2 gate, logs the run, registers a version, and aliases it `candidate` if it scores at least as well as `champion` |
| Fresh labelled data | `app/src/housing/fresh_data.py`, `make add-data` | CSV batches of real sales (inputs plus observed price), stored as runs in the `housing-labelled-data` experiment with their row count and SHA-256. Every retrain trains on the base dataset plus all batches, after checking each hash and the schema |
| Drift trigger | `mlops/retrain-trigger.yaml`, `app/src/housing/trigger.py` | Alertmanager's webhook for `HousingInputDrift`. Creates a Job from the retrain CronJob, unless one is running or an alert-started retrain ran in the last 6 hours. RBAC: read that CronJob, list and create Jobs |
| Registry client | `app/src/housing/registry.py` | The few REST calls the lab needs, standard library only, so the serving image gains no dependencies or CVEs |
| Model source | `app/src/housing/model_source.py` | At start-up: empty `MODEL_URI` loads the baked model; otherwise downloads that version and refuses to start on a hash mismatch, a non-numeric version, or a scikit-learn minor different from training |
| Promotion | `scripts/promote_model.py` (`make promote-model`) | Writes the version and hash into `k8s/overlays/prod/model.yaml` and moves `champion` to it |
| Alerts | `monitoring/prometheus-rules.yaml` | `HousingRetrainingFailed`, `HousingRetrainingStale` (no success in 8 days) |

## Promote a model

```bash
make retrain                 # or wait for Sunday; follows the job log
make promote-model           # pins the candidate in k8s/overlays/prod/model.yaml
git commit -am "model: promote models:/housing-price/3" && git push
make rollout                 # watch the canary, including the model-quality check
```

Roll back to any earlier version with `make promote-model VERSION=2`, or empty both
values in `model.yaml` to go back to the model inside the image.

## Retraining on drift

```bash
make drift-demo              # fresh labelled batch from a richer market + 35 min of drifted traffic
make retrain-trigger-test    # or skip the wait: send the trigger the alert Alertmanager would
kubectl -n mlops get jobs -w # housing-retrain-alert-<time> appears and completes
make promote-model           # then commit, and the new model ships as a canary
```

The drift alert answers "the inputs moved". It cannot say whether the model got worse:
that needs the sale prices, which arrive later. Retraining only helps once some of those
arrive, which is why the trigger is paired with fresh labelled batches. The retrain logs
which batches it learned from (`data_batches` tag) and why it ran (`trigger`:
`schedule`, `manual` or `alert:HousingInputDrift`).

The loop stops at a candidate on purpose. A model retrained on a few days of a shifted
market can be worse elsewhere, so promotion stays a reviewed commit and a canary.
Because each pod exports the training quartiles of the model it serves, the drift
baseline moves with the promoted model and the alert resolves on its own.

## Design choices

**Promotion is a Git commit, not an alias flip.** Aliases move; prod should not move
with them. Pinning version and hash in Git means every model change is reviewed,
audited and released as a canary, and `git revert` rolls it back.

**The hash is checked, not trusted.** A model is a pickle: loading one runs code. The
API recomputes the SHA-256 of what MLflow served and compares it with the value in Git
before calling `joblib.load`.

**Same image for training and serving.** The CronJob runs the CI-signed housing-api
image (CI pins it next to prod's digest), so the code that trains a model is the code
that loads it, and Kyverno verifies it like any other housing-api image.

**MLflow is not a hard dependency of the default path.** Until a model is promoted,
prod serves the baked model and never calls MLflow. After promotion, a new pod that
cannot reach MLflow exits at start-up and never becomes ready, so it receives no
traffic; pods already running keep serving.

## Backups

Everything MLflow knows sits on one volume: the SQLite registry (`mlflow.db`: runs,
model versions, aliases) and the artifact store (the model files prod pins by SHA-256).
Lose that volume and a pinned `MODEL_URI` points at nothing.

| Piece | Where |
|---|---|
| Nightly backup, 02:30 UTC | CronJob `mlflow-backup` (`mlops/backup-cronjob.yaml`) |
| Archives, newest 14 kept | `~/.local/share/devops-homelab/backups/mlflow-<UTC time>.tar.gz` |
| Back up now | `make mlflow-backup` |
| Restore the newest, or one by name | `make mlflow-restore` or `make mlflow-restore BACKUP=mlflow-20261221-023000.tar.gz` |
| Alerts | `MlflowBackupFailed`, `MlflowBackupStale` (no success in 2 days) |

The job copies SQLite with its online backup API, so the copy is consistent while
MLflow keeps writing (copying the file could catch a half-written page), runs an
integrity check on the copy, and packs it with the artifacts. It runs the MLflow image
itself, read-only on MLflow's volume.

The archives live outside the cluster. On kind, `make up` creates the folder and kind
mounts it into every node, so the backups survive `make down`; the pods see it as a
PersistentVolumeClaim, which the `restricted` Pod Security level allows. On EKS the same
claim gets an encrypted EBS volume from the `homelab-backups` StorageClass.

A restore unpacks the archive beside the live data and checks it first, so a bad archive
changes nothing. Only then does it swap the data in, keeping what it replaced in
`pre-restore/` on MLflow's volume. It pauses Argo CD's self-heal for the `mlops` app while
MLflow is stopped and turns it back on at the end.

CI proves the whole loop on every commit: back up, delete MLflow's database, restore,
and check that every registered version is back.

## Limits

The public dataset never changes, so without fresh labelled batches the weekly run
reproduces the same model. In the lab the batches come from `make drift-demo` or
`make add-data`; a real deployment would feed them from wherever sale prices land. Live
accuracy (comparing predictions with those prices once they arrive) is the next step
and would give the canary a better signal than the held-out R2.
