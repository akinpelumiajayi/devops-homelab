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
  description = "hostPort on kind (Envoy binds node ports 80/443 on the ingress-ready node); loadBalancer on a cloud cluster"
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

variable "https_port" {
  description = "Port clients use for HTTPS. The Gateway redirects http to this port; on kind it is the host port mapped to the cluster's 443."
  type        = number
  default     = 443
}

variable "ca_dir" {
  description = "Directory holding the lab CA (tls.crt, tls.key) from scripts/lab_ca.sh. cert-manager signs the Gateway certificate with it."
  type        = string
}

variable "edge_load_balancer_class" {
  description = "loadBalancerClass for the Envoy Service in loadBalancer mode (EKS Auto Mode: eks.amazonaws.com/nlb). Empty for the cluster default."
  type        = string
  default     = ""
}

variable "metrics_server_insecure_tls" {
  description = "Skip kubelet certificate verification in metrics-server. Needed on kind (self-signed kubelet certs), not on managed clusters."
  type        = bool
  default     = true
}

variable "backup_node_path" {
  description = "Path on every node where backups go (kind: the host folder mounted into the nodes). Creates the homelab-backups PersistentVolume. Empty when the cluster provides the homelab-backups StorageClass instead (EKS)."
  type        = string
  default     = ""
}
