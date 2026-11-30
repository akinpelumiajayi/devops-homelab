terraform {
  required_version = ">= 1.6.0"

  required_providers {
    kind = {
      source  = "tehcyx/kind"
      version = "~> 0.6"
    }
    helm = {
      source  = "hashicorp/helm"
      version = "~> 2.16"
    }
    kubernetes = {
      source  = "hashicorp/kubernetes"
      version = "~> 2.33"
    }
  }

  # Local state keeps the lab self-contained. Swap for an S3 or GCS backend
  # with locking when more than one person applies changes.
  backend "local" {
    path = "terraform.tfstate"
  }
}
