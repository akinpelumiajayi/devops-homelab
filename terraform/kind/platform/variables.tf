variable "cluster_state_path" {
  description = "State file of the cluster stage, relative to this folder"
  type        = string
  default     = "../cluster/terraform.tfstate"
}

variable "base_domain" {
  description = "Wildcard domain that resolves to 127.0.0.1. localtest.me works with no DNS setup."
  type        = string
  default     = "localtest.me"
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
  description = "Where scripts/sealing_key.sh keeps the Sealed Secrets keypair. Outside the repo on purpose."
  type        = string
  default     = "~/.config/devops-homelab/sealed-secrets"
}

variable "ca_dir" {
  description = "Where scripts/lab_ca.sh keeps the lab CA that signs the Gateway certificate. Outside the repo on purpose."
  type        = string
  default     = "~/.config/devops-homelab/ca"
}
