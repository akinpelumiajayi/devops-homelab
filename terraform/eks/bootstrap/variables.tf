variable "region" {
  description = "AWS region of the state bucket. Use the same region as the EKS stages."
  type        = string
  default     = "eu-west-2"
}

variable "bucket_prefix" {
  description = "Start of the bucket name; the account ID and region are appended"
  type        = string
  default     = "devops-homelab-tfstate"
}

variable "tags" {
  description = "Tags applied to every AWS resource"
  type        = map(string)
  default = {
    project    = "devops-homelab"
    managed-by = "terraform"
  }
}
