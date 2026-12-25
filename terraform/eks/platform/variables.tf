variable "region" {
  description = "AWS region of the state bucket (the bootstrap stage creates it in the cluster's region)"
  type        = string
  default     = "eu-west-2"
}

variable "state_bucket" {
  description = "S3 bucket holding the cluster stage's state: terraform -chdir=../bootstrap output -raw bucket"
  type        = string
}

variable "base_domain" {
  description = "The domain the Gateway certificate covers. Point *.<base_domain> at the Gateway's load balancer after apply (see docs/eks.md)."
  type        = string
}

variable "grafana_admin_password" {
  description = "Grafana admin password. Set through TF_VAR_grafana_admin_password, never commit it."
  type        = string
  sensitive   = true
}

variable "gitops_repo_url" {
  description = "Git repository Argo CD watches for the app manifests"
  type        = string
  default     = "https://github.com/akinpelumiajayi/devops-homelab.git"
}

variable "gitops_revision" {
  description = "Branch or tag Argo CD tracks"
  type        = string
  default     = "main"
}

variable "sealing_key_dir" {
  description = "Same Sealed Secrets keypair as the kind lab, so the SealedSecrets in Git decrypt here too"
  type        = string
  default     = "~/.config/devops-homelab/sealed-secrets"
}

variable "ca_dir" {
  description = "CA that signs the Gateway certificate for base_domain. Create it with: BASE_DOMAIN=<base_domain> CA_DIR=<this dir> ./scripts/lab_ca.sh"
  type        = string
  default     = "~/.config/devops-homelab/ca-eks"
}
