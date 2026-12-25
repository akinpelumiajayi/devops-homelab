terraform {
  required_version = ">= 1.10.0"

  required_providers {
    helm = {
      source  = "hashicorp/helm"
      version = "~> 3.3"
    }
    kubernetes = {
      source  = "hashicorp/kubernetes"
      version = "~> 3.6"
    }
  }

  # Same bucket as the cluster stage, its own key:
  #
  #   terraform init -backend-config=../backend.hcl
  backend "s3" {
    key = "devops-homelab/eks/platform.tfstate"
  }
}
