terraform {
  required_version = ">= 1.6.0"

  required_providers {
    kind = {
      source  = "tehcyx/kind"
      version = "~> 0.13"
    }
  }

  # Local state keeps the lab self-contained and free. The platform stage reads this
  # file (see ../platform/main.tf). The EKS stages keep their state in S3 instead.
  backend "local" {
    path = "terraform.tfstate"
  }
}
