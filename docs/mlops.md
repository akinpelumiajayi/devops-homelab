# MLOps: scheduled retraining and the model registry

The model ships two ways. By default it is baked into the image at build time, so one
image digest names one model. Once you promote a retrained model, prod serves a
version from the MLflow registry instead, pinned in Git by version **and** SHA-256, so it
is just as immutable as the image digest.

```mermaid
flowchart LR
  cron[CronJob housing-retrain<br/>weekly, same signed image as prod] -->|fetch + verify SHA-256| data[(dataset)]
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

## Limits

The public dataset never changes, so weekly runs produce the same model. The pipeline
is real; point `DATA_URL` at a fresh labelled export (and update or empty
`DATA_SHA256`) to make retraining meaningful. Live accuracy still needs delayed
ground-truth labels, which is on the roadmap.
