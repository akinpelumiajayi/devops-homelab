variable "base_domain" {
  description = "Wildcard domain for ingress hosts"
  type        = string
}

variable "grafana_admin_password" {
  description = "Grafana admin password"
  type        = string
  sensitive   = true
}

variable "gitops_repo_url" {
  description = "Repository Argo CD syncs from"
  type        = string
}

variable "gitops_revision" {
  description = "Branch or tag Argo CD tracks"
  type        = string
}
