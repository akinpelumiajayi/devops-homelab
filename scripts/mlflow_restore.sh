#!/usr/bin/env bash
# Restore MLflow (registry database and model artifacts) from a backup archive.
#
#   make mlflow-restore                                   # the newest backup
#   make mlflow-restore BACKUP=mlflow-20261221-023000.tar.gz
#
# Pauses Argo CD's self-heal for the mlops app, stops MLflow, swaps the data in with a
# one-off Job and starts MLflow again. The data it replaces is kept on MLflow's volume as
# pre-restore/ (only the latest one), so a restore can itself be undone.
set -euo pipefail

dir="${BACKUP_DIR:-$HOME/.local/share/devops-homelab/backups}"
name="${BACKUP:-}"
if [[ -z $name ]]; then
  name=$(find "$dir" -maxdepth 1 -name 'mlflow-*.tar.gz' -printf '%f\n' 2>/dev/null | sort | tail -1)
fi
[[ -n $name && -s "$dir/$name" ]] || { echo "no backup ${name:-found} in $dir (run make mlflow-backup)"; exit 1; }
[[ $name =~ ^mlflow-[0-9]{8}-[0-9]{6}\.tar\.gz$ ]] || { echo "unexpected backup name: $name"; exit 1; }

image=$(kubectl -n mlops get deploy mlflow -o jsonpath='{.spec.template.spec.containers[0].image}')
job="mlflow-restore-$(date +%s)"
echo "Restoring $name into MLflow ($image)"

resume_sync() {
  kubectl -n argocd patch application mlops --type merge \
    -p '{"spec":{"syncPolicy":{"automated":{"prune":true,"selfHeal":true}}}}' >/dev/null 2>&1 || true
  kubectl -n mlops scale deploy/mlflow --replicas=1 >/dev/null
}
trap resume_sync EXIT

# Self-heal would scale MLflow straight back up while its files are being replaced.
kubectl -n argocd patch application mlops --type merge -p '{"spec":{"syncPolicy":{"automated":null}}}' >/dev/null 2>&1 || true
kubectl -n mlops scale deploy/mlflow --replicas=0
kubectl -n mlops wait --for=delete pod -l app.kubernetes.io/name=mlflow --timeout=120s

kubectl apply -f - <<EOF
apiVersion: batch/v1
kind: Job
metadata:
  name: $job
  namespace: mlops
spec:
  backoffLimit: 0
  ttlSecondsAfterFinished: 600
  template:
    metadata:
      labels:
        app.kubernetes.io/name: mlflow-restore
    spec:
      restartPolicy: Never
      automountServiceAccountToken: false
      securityContext:
        runAsNonRoot: true
        runAsUser: 10001
        runAsGroup: 10001
        seccompProfile: { type: RuntimeDefault }
      containers:
        - name: restore
          image: $image
          imagePullPolicy: IfNotPresent
          env:
            - { name: ARCHIVE, value: "/backups/$name" }
          command:
            - python
            - -c
            - |
              import os, shutil, sqlite3, tarfile
              root = "/mlflow"
              stage = os.path.join(root, ".restore-staging")
              keep = os.path.join(root, "pre-restore")
              # Unpack and verify beside the live data first: a bad archive changes nothing.
              shutil.rmtree(stage, ignore_errors=True)
              os.makedirs(stage)
              with tarfile.open(os.environ["ARCHIVE"]) as tar:
                  members = [m for m in tar.getmembers()
                             if m.name in ("mlflow.db", "artifacts") or m.name.startswith("artifacts/")]
                  tar.extractall(stage, members=members, filter="data")
              db = sqlite3.connect(os.path.join(stage, "mlflow.db"))
              check = db.execute("PRAGMA integrity_check").fetchone()[0]
              versions = db.execute("SELECT count(*) FROM model_versions").fetchone()[0]
              db.close()
              if check != "ok":
                  shutil.rmtree(stage)
                  raise SystemExit(f"archive failed its integrity check, nothing changed: {check}")
              # Swap: the current data becomes pre-restore/, the staged data goes live.
              shutil.rmtree(keep, ignore_errors=True)
              os.makedirs(keep)
              for item in ("mlflow.db", "artifacts"):
                  if os.path.exists(os.path.join(root, item)):
                      os.rename(os.path.join(root, item), os.path.join(keep, item))
                  if os.path.exists(os.path.join(stage, item)):
                      os.rename(os.path.join(stage, item), os.path.join(root, item))
              shutil.rmtree(stage)
              print(f"restore ok: {versions} model versions; previous data kept in {keep}")
          resources:
            requests: { cpu: 50m, memory: 128Mi }
            limits: { cpu: 500m, memory: 512Mi }
          securityContext:
            allowPrivilegeEscalation: false
            readOnlyRootFilesystem: true
            capabilities: { drop: ["ALL"] }
          volumeMounts:
            - { name: data, mountPath: /mlflow }
            - { name: backups, mountPath: /backups, readOnly: true }
            - { name: tmp, mountPath: /tmp }
      volumes:
        - name: data
          persistentVolumeClaim: { claimName: mlflow }
        - name: backups
          persistentVolumeClaim: { claimName: mlflow-backups, readOnly: true }
        - name: tmp
          emptyDir: { sizeLimit: 256Mi }
EOF

if ! kubectl -n mlops wait --for=condition=complete "job/$job" --timeout=300s; then
  kubectl -n mlops logs "job/$job" || true
  echo "Restore failed before the swap: MLflow restarts on its current data, unchanged."
  exit 1
fi
kubectl -n mlops logs "job/$job"

resume_sync
trap - EXIT
kubectl -n mlops rollout status deploy/mlflow --timeout=180s
echo "MLflow is back on $name."
