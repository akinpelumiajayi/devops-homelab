# Running the platform on Amazon EKS

`terraform/eks` builds the same platform on AWS. Only the bottom layer changes:

| Layer | kind lab (`terraform/kind/`) | EKS (`terraform/eks/`) |
|---|---|---|
| Network | Docker bridge | VPC, 3 AZs, private subnets for nodes, one NAT gateway, flow logs |
| Cluster | kind, 3 containers | EKS **Auto Mode**: AWS runs the nodes (Karpenter), EBS and load balancers |
| Entry point | Envoy binds host port 80 on a node | Envoy behind an internet-facing NLB (`edge_mode = "loadBalancer"`) |
| Storage | local-path | `gp3` StorageClass, encrypted |
| DNS | `*.localtest.me` → 127.0.0.1 | your zone: `*.<base_domain>` CNAME → the NLB |
| Kubernetes API | local | public endpoint limited to `api_allowed_cidrs`, plus private access |
| Platform, apps, policies | `modules/platform` + Git | **the same** `modules/platform` + Git |
| Terraform state | local files | S3 bucket: encrypted with its own KMS key, versioned, locked |

Argo CD, the canary, Kyverno, Sealed Secrets, MLflow and monitoring are the exact code CI
tests on kind. The Sealed Secrets keypair is shared too, so the SealedSecrets in Git
decrypt on EKS without resealing.

> **Status:** validated in CI on every commit (`terraform validate`, tflint, checkov) but
> not applied there, as that needs an AWS account. Treat a first apply as a first
> deployment: read the plan.

## Cost

Rough on-demand prices in eu-west-2. Check current pricing before you apply.

| Item | About |
|---|---|
| EKS control plane | $0.10/hour, ~$73/month |
| Auto Mode nodes (2-3 small instances for this platform) + Auto Mode fee | ~$60–120/month |
| NAT gateway | ~$35/month plus data |
| Network Load Balancer | ~$18/month plus usage |
| EBS (Loki, Tempo, MLflow, ~15 GB) and CloudWatch logs | a few dollars |
| State bucket and its KMS key (stay after teardown) | ~$1/month |

About **$6–8 a day** while it runs. Destroying the two stages stops all of it but the
state bucket.

## Three stages

```
terraform/eks/
  bootstrap/   once per account: the S3 bucket (and KMS key) that holds the state below
  cluster/     VPC + EKS                         state: s3://<bucket>/devops-homelab/eks/cluster.tfstate
  platform/    StorageClasses + modules/platform  state: s3://<bucket>/devops-homelab/eks/platform.tfstate
```

The platform stage reads the cluster stage's outputs (endpoint, CA, name) from its state
in S3 with `terraform_remote_state`. Its providers are therefore always configured with a
cluster that already exists. In a single root, the API address was unknown until the
cluster was built, which broke plans whenever the cluster had to be replaced.

State lives in S3, not on a laptop. It survives a lost machine, CI and teammates can use
it, `use_lockfile` makes a second apply wait instead of corrupting it, and versioning keeps
90 days of earlier copies. It contains secrets (the Grafana password, among others), so
the bucket refuses plain HTTP, blocks public access and encrypts with its own KMS key. The
bootstrap stage keeps its own state locally, because a bucket can't hold the state that
creates it.

## Bring it up

You need the AWS CLI with credentials, Terraform 1.10+, and a DNS zone you control.

```bash
# 0. Once per AWS account: the state bucket.
cd terraform/eks/bootstrap
terraform init && terraform apply
terraform output -raw backend_config > ../backend.hcl   # git-ignored
terraform output -raw bucket                            # for platform/terraform.tfvars

# 1. The cluster (about 15 minutes).
cd ../cluster
cp terraform.tfvars.example terraform.tfvars   # set api_allowed_cidrs (your IP /32)
terraform init -backend-config=../backend.hcl
terraform plan -out cluster.plan               # read it
terraform apply cluster.plan
$(terraform output -raw kubeconfig_command)

# 2. The platform (about 10 minutes).
cd ../platform
cp terraform.tfvars.example terraform.tfvars   # set state_bucket and base_domain
export TF_VAR_grafana_admin_password='change-me'
../../../scripts/sealing_key.sh                 # same sealing key as the kind lab
BASE_DOMAIN=<base_domain> CA_DIR=~/.config/devops-homelab/ca-eks ../../../scripts/lab_ca.sh
terraform init -backend-config=../backend.hcl
terraform plan -out platform.plan
terraform apply platform.plan
eval "$(terraform output -raw gateway_hostname_command)"   # the NLB hostname
```

Create a wildcard CNAME `*.<base_domain>` pointing at that hostname, then open
`https://grafana.<base_domain>` and the other URLs from `terraform output urls`.

## Tear it down

Platform first, then the cluster:

```bash
kubectl delete pvc --all --all-namespaces --wait=false   # releases EBS volumes once pods stop
terraform -chdir=terraform/eks/platform destroy
terraform -chdir=terraform/eks/cluster destroy
```

Order matters on EKS. Some AWS resources are created by controllers inside the cluster,
not by Terraform. Destroying the platform deletes the Envoy Service, and Auto Mode then
deletes the NLB it made. Destroy the cluster first and that NLB is orphaned: it keeps
billing and holds the VPC's subnets, so the VPC can't be deleted. (On kind the order
doesn't matter, because deleting the cluster deletes everything in it. That's why `make
down` only destroys the kind cluster stage.)

The state bucket stays (`prevent_destroy`), ready for next time. To remove it too: empty
it in S3 (every version), remove `prevent_destroy` in `bootstrap/main.tf`, then run
`terraform -chdir=terraform/eks/bootstrap destroy`. The KMS key waits 30 days before it
is deleted.

EBS volumes are a different story: uninstalling a Helm chart or an Argo CD app leaves its
PersistentVolumeClaims behind, and a volume whose claim outlives the cluster stays (and
bills) in your account. Deleting the claims first lets Auto Mode delete the volumes. Check
EC2 → Volumes afterwards anyway.

## Production gaps, on purpose

This is the lab on EKS, not a production design. Next steps would be:

- TLS from a public CA: the Gateway already terminates HTTPS with cert-manager, but signs with your own CA (`ca_dir`, created with `BASE_DOMAIN=<your domain> CA_DIR=~/.config/devops-homelab/ca-eks ./scripts/lab_ca.sh`). For visitors' browsers, swap the ClusterIssuer for Let's Encrypt with a DNS-01 solver
- External Secrets Operator with AWS Secrets Manager, replacing Sealed Secrets there
- Backups off the cluster: MLflow's nightly archives land on an EBS volume (StorageClass `homelab-backups`, `Retain`). Velero or AWS Backup with S3 would take them, and every other volume, out of the cluster and the AZ
- Applies from CI (plan on every PR, apply after approval) with an IAM role, instead of from a laptop
- A NAT gateway per AZ, and WAF in front of the load balancer
- IAM access entries for a team instead of the creator's admin access
