terraform {
  required_version = ">= 1.10.0"

  required_providers {
    aws = {
      source  = "hashicorp/aws"
      version = "~> 6.0"
    }
    helm = {
      source  = "hashicorp/helm"
      version = "~> 3.3"
    }
    kubernetes = {
      source  = "hashicorp/kubernetes"
      version = "~> 3.6"
    }
  }

  # Local state by default, so `terraform validate` and a first try need nothing in
  # AWS. For real use, keep state in S3 with native locking (Terraform 1.10+):
  #
  #   backend "s3" {
  #     bucket       = "<your-state-bucket>"
  #     key          = "devops-homelab/eks.tfstate"
  #     region       = "eu-west-2"
  #     encrypt      = true
  #     use_lockfile = true
  #   }
}
