# Secrets: Sealed Secrets in Git

Secrets live in Git, encrypted. The [Sealed Secrets](https://github.com/bitnami-labs/sealed-secrets)
controller in the cluster holds the private key and turns each `SealedSecret` into a normal
`Secret`. Anyone can encrypt with the public certificate; only the cluster can decrypt.

| What | Where |
|---|---|
| Public certificate (commit it) | `platform/sealed-secrets/pub-cert.pem` |
| Private key (never commit it) | `~/.config/devops-homelab/sealed-secrets/tls.key` |
| Sealed MLflow login | `mlops/mlflow-basic-auth.sealed.yaml` |
| Plaintext MLflow password (for you) | `~/.config/devops-homelab/mlflow-password` |
| Controller | `kube-system/sealed-secrets-controller`, installed by Terraform |

## What it protects today

The MLflow UI and API at `mlflow.localtest.me`. An Envoy Gateway `SecurityPolicy`
(`mlops/securitypolicy.yaml`) requires basic auth on that route, checked against the
htpasswd in the sealed secret. In-cluster clients (the retraining Job and the API pods)
reach MLflow on `mlflow.mlops.svc` instead, limited by the `mlflow-allow` NetworkPolicy.

```bash
curl -u "admin:$(cat ~/.config/devops-homelab/mlflow-password)" https://mlflow.localtest.me/
```

## One key for the life of the lab

By default the controller generates a new key in every cluster, so the SealedSecrets in
Git would stop decrypting after each `make down && make up`. `make up` runs
`scripts/sealing_key.sh` first, which creates a 4096-bit RSA keypair once, and Terraform
installs it as the controller's active key before the controller starts. A rebuilt lab
decrypts the same files.

**Back up `~/.config/devops-homelab/sealed-secrets/`.** Lose it and every SealedSecret in the
repo has to be resealed. The key also sits in the local Terraform state, which is
git-ignored; a remote backend would need encryption at rest.

## Rotate the MLflow password

```bash
make mlflow-password           # new random 32-character password, sealed into mlops/
git commit -am "secrets: rotate MLflow login" && git push
```

Argo CD syncs the file, the controller updates the Secret, and Envoy uses the new login
within seconds. `make promote-model` reads the new password from the saved file.

## Forking this repo

The committed SealedSecret was sealed for the original author's key and cannot decrypt
in your cluster. After your first `make up`, which creates your own key:

```bash
cp ~/.config/devops-homelab/sealed-secrets/tls.crt platform/sealed-secrets/pub-cert.pem
make mlflow-password
git add platform/sealed-secrets/pub-cert.pem mlops/mlflow-basic-auth.sealed.yaml
git commit -m "secrets: seal for my lab" && git push
```

`scripts/sealing_key.sh` warns when the committed certificate does not match your key.
CI does the same thing on every run: it reseals a login with its throwaway cluster's
certificate and checks that the Gateway answers 401 without it and 200 with it.

## Choices and limits

- **Why not External Secrets Operator?** It syncs from a secret manager (Vault, AWS
  Secrets Manager, ...). A self-contained lab has none, and running Vault would add more
  to operate than it protects. On EKS, External Secrets with AWS Secrets Manager is the
  better fit.
- **Why does Grafana's password stay a Terraform variable?** Grafana is installed by
  Terraform, and SealedSecrets arrive through Argo CD, which Terraform installs later. A
  Grafana that waits for a sealed secret would deadlock `terraform apply`.
- **Why a random password?** Envoy Gateway only accepts `{SHA}` htpasswd entries (unsalted
  SHA-1), which are weak for human-chosen passwords. A long random one is not.

## TLS: the lab CA

The Gateway serves every `*.localtest.me` host over HTTPS. cert-manager issues the
certificate (`envoy-gateway-system/edge-tls`) from the ClusterIssuer `homelab-ca`, which
signs with the lab CA. No public CA can sign `localtest.me`, so the lab brings its own.

| What | Where |
|---|---|
| CA certificate (safe to share) | `~/.config/devops-homelab/ca/tls.crt` |
| CA private key (never commit it) | `~/.config/devops-homelab/ca/tls.key` |
| In the cluster | Secret `cert-manager/lab-ca`, installed by Terraform |
| Gateway certificate | Secret `envoy-gateway-system/edge-tls`, 90 days, renewed at 60 |

`make up` runs `scripts/lab_ca.sh`, which creates the CA once (EC P-256, valid 10 years).
It is name-constrained to `localtest.me`: even on a machine that trusts it, it cannot sign
a certificate a browser accepts for any other domain.

Trust it once per machine:

```bash
make trust-ca
```

That adds it to the WSL or Linux system store (curl, Python, the scripts) and, on WSL, to
your Windows user's store (Chrome, Edge). Restart the browser afterwards. Firefox has
its own store: Settings, Privacy & Security, Certificates, View Certificates, Authorities,
Import, then pick the `tls.crt` above.

Back the CA up with the sealing key. Both live under `~/.config/devops-homelab/`, so the
same archive covers them:

```bash
tar czf ~/homelab-keys.tgz -C ~/.config devops-homelab
```

Lose the CA and nothing breaks: delete the folder, `make up` creates a new CA and
certificate, and you run `make trust-ca` again. Remove the old one from Windows with
`certmgr.msc`, Trusted Root Certification Authorities, `devops-homelab CA`.
