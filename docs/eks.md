# Running the platform on Amazon EKS

`terraform/eks` builds the same platform on AWS. Only the bottom layer changes:

| Layer | kind lab (`terraform/`) | EKS (`terraform/eks/`) |
|---|---|---|
| Network | Docker bridge | VPC, 3 AZs, private subnets for nodes, one NAT gateway, flow logs |
| Cluster | kind, 3 containers | EKS **Auto Mode**: AWS runs the nodes (Karpenter), EBS and load balancers |
| Entry point | Envoy binds host port 80 on a node | Envoy behind an internet-facing NLB (`edge_mode = "loadBalancer"`) |
| Storage | local-path | `gp3` StorageClass, encrypted |
| DNS | `*.localtest.me` → 127.0.0.1 | your zone: `*.<base_domain>` CNAME → the NLB |
| Kubernetes API | local | public endpoint limited to `api_allowed_cidrs`, plus private access |
| Platform, apps, policies | `modules/platform` + Git | **the same** `modules/platform` + Git |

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

About **$6–8 a day** while it runs. `terraform destroy` stops all of it.

## Bring it up

You need the AWS CLI with credentials, Terraform 1.10+, and a DNS zone you control.

```bash
cd terraform/eks
cp terraform.tfvars.example terraform.tfvars   # set api_allowed_cidrs (your IP /32) and base_domain
export TF_VAR_grafana_admin_password='change-me'
../../scripts/sealing_key.sh                    # same sealing key as the kind lab
terraform init
terraform plan -out eks.plan                    # read it
terraform apply eks.plan                        # about 20 minutes

$(terraform output -raw kubeconfig_command)
eval "$(terraform output -raw gateway_hostname_command)"   # the NLB hostname
```

Create a wildcard CNAME `*.<base_domain>` pointing at that hostname, then open
`http://grafana.<base_domain>` and the other URLs from `terraform output urls`.

## Tear it down

```bash
kubectl delete pvc --all --all-namespaces --wait=false   # releases EBS volumes once pods stop
terraform destroy
```

The NLB is deleted with the Envoy Service, which Terraform removes before the cluster.
EBS volumes are a different story: uninstalling a Helm chart or an Argo CD app leaves its
PersistentVolumeClaims behind, and a volume whose claim outlives the cluster stays (and
bills) in your account. Deleting the claims first lets Auto Mode delete the volumes. Check
EC2 → Volumes afterwards anyway.

## Production gaps, on purpose

This is the lab on EKS, not a production design. Next steps would be:

- TLS from a public CA: the Gateway already terminates HTTPS with cert-manager, but signs with your own CA (`ca_dir`, created with `BASE_DOMAIN=<your domain> CA_DIR=~/.config/devops-homelab/ca-eks ./scripts/lab_ca.sh`). For visitors' browsers, swap the ClusterIssuer for Let's Encrypt with a DNS-01 solver
- External Secrets Operator with AWS Secrets Manager, replacing Sealed Secrets there
- Backups off the cluster: MLflow's nightly archives land on an EBS volume (StorageClass `homelab-backups`, `Retain`). Velero or AWS Backup with S3 would take them, and every other volume, out of the cluster and the AZ
- Remote state in S3 with locking (the backend block is ready in `versions.tf`)
- A NAT gateway per AZ, and WAF in front of the load balancer
- IAM access entries for a team instead of the creator's admin access
