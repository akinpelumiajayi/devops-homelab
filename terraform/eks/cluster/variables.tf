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
  description = "EKS Kubernetes version. Keep it in step with the kind lab (terraform/kind/cluster/variables.tf)."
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

variable "tags" {
  description = "Tags applied to every AWS resource"
  type        = map(string)
  default = {
    project    = "devops-homelab"
    managed-by = "terraform"
  }
}
