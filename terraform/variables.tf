variable "cluster_name" {
  description = "Name of the kind cluster"
  type        = string
  default     = "homelab"
}

variable "kubernetes_version" {
  description = "kindest/node image tag"
  type        = string
  default     = "v1.31.2"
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
