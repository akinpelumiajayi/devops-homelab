variable "cluster_name" {
  description = "Name of the kind cluster"
  type        = string
  default     = "homelab"
}

variable "node_image" {
  description = "kindest/node image, pinned by digest. Use an image listed in the release notes of the kind version Ansible installs."
  type        = string
  default     = "kindest/node:v1.35.8@sha256:07b2536e30b803ed61d1677a79df6115f798ce64c80f9e22f6ed45afd09323c0"

  validation {
    condition     = can(regex("^kindest/node:v1\\.[0-9]+\\.[0-9]+@sha256:[a-f0-9]{64}$", var.node_image))
    error_message = "node_image must be kindest/node:vX.Y.Z@sha256:<digest>."
  }
}

variable "http_port" {
  description = "Host port mapped to the cluster's HTTP entry point. Change it to run a second cluster beside the first."
  type        = number
  default     = 80
}

variable "https_port" {
  description = "Host port mapped to the cluster's HTTPS entry point"
  type        = number
  default     = 443
}

variable "worker_count" {
  description = "Number of worker nodes"
  type        = number
  default     = 2

  validation {
    condition     = var.worker_count >= 1 && var.worker_count <= 5
    error_message = "worker_count must be between 1 and 5."
  }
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

variable "backup_dir" {
  description = "Folder on this machine that receives the MLflow backups. make up creates it. Changing it recreates the cluster (kind mounts it at creation)."
  type        = string
  default     = "~/.local/share/devops-homelab/backups"
}
