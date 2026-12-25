terraform {
  required_version = ">= 1.10.0"

  required_providers {
    aws = {
      source  = "hashicorp/aws"
      version = "~> 6.0"
    }
  }

  # Local on purpose: the bucket this root creates cannot hold the state that creates it.
  backend "local" {
    path = "terraform.tfstate"
  }
}
