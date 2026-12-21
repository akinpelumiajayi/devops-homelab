variable "region" {
  description = "AWS region"
  type        = string
  default     = "eu-west-2"
}

variable "cluster_name" {
  description = "EKS cluster name"
  type        = string
  default     = "homelab"
}

variable "kubernetes_version" {
  description = "EKS Kubernetes version. Keep it in step with the kind lab (terraform/variables.tf)."
  type        = string
  default     = "1.35"
}

variable "vpc_cidr" {
  description = "CIDR of the cluster VPC"
  type        = string
  default     = "10.42.0.0/16"
}

variable "api_allowed_cidrs" {
  description = "CIDRs allowed to reach the public Kubernetes API endpoint, for example your own IP as a /32. No default on purpose: an API open to the internet is a choice, not an accident."
  type        = list(string)

  validation {
    condition     = length(var.api_allowed_cidrs) > 0 && !contains(var.api_allowed_cidrs, "0.0.0.0/0")
    error_message = "Set api_allowed_cidrs to specific ranges (for example [\"203.0.113.7/32\"]), not 0.0.0.0/0."
  }
}

variable "base_domain" {
  description = "A DNS zone you control. Point *.<base_domain> at the Gateway's load balancer after apply (see docs/eks.md)."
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

variable "tags" {
  description = "Tags applied to every AWS resource"
  type        = map(string)
  default = {
    project    = "devops-homelab"
    managed-by = "terraform"
  }
}
