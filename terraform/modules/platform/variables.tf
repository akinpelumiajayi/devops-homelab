variable "base_domain" {
  description = "Wildcard domain the Gateway serves hosts under"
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

variable "edge_mode" {
  description = "hostPort on kind (Envoy binds host ports 80/443 on the ingress-ready node); loadBalancer on a cloud cluster"
  type        = string
  default     = "hostPort"

  validation {
    condition     = contains(["hostPort", "loadBalancer"], var.edge_mode)
    error_message = "edge_mode must be hostPort or loadBalancer."
  }
}

variable "edge_service_annotations" {
  description = "Annotations for the Envoy LoadBalancer Service in loadBalancer mode"
  type        = map(string)
  default     = {}
}

variable "sealing_key_dir" {
  description = "Directory holding the lab's Sealed Secrets keypair (tls.crt, tls.key) from scripts/sealing_key.sh. Empty, or no files there, lets the controller generate its own."
  type        = string
  default     = ""
}
