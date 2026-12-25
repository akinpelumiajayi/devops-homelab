terraform {
  required_version = ">= 1.10.0"

  required_providers {
    aws = {
      source  = "hashicorp/aws"
      version = "~> 6.0"
    }
  }

  # State in S3: it outlives this machine, is shared with CI and teammates, and an S3
  # lock file stops two applies at once. Bucket, region and KMS key come from the file
  # ../bootstrap writes:
  #
  #   terraform init -backend-config=../backend.hcl
  backend "s3" {
    key = "devops-homelab/eks/cluster.tfstate"
  }
}
