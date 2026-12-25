# Stage 1 of 2 for EKS: the network and the cluster, and nothing that runs inside it.
#
# Same platform as the kind lab, on Amazon EKS. A VPC and an EKS cluster in Auto Mode
# (AWS runs the nodes, EBS storage and load balancers) replace the kind cluster. The
# platform (stage 2, ../platform) is the same module CI tests on kind, in its own root
# and state, reading this stage's outputs from S3.
#
# Validated in CI (fmt, validate, tflint, checkov); not applied there. Costs money:
# see docs/eks.md before `terraform apply`.

provider "aws" {
  region = var.region

  default_tags {
    tags = var.tags
  }
}

data "aws_availability_zones" "available" {
  # checkov:skip=CKV_AWS_394: slice() below takes the first three zones by name; AWS adds new zones after them.
  state = "available"

  filter {
    name   = "opt-in-status"
    values = ["opt-in-not-required"]
  }
}

locals {
  azs = slice(data.aws_availability_zones.available.names, 0, 3)
}

module "vpc" {
  # checkov:skip=CKV_TF_1: Registry module pinned to a minor range; Dependabot raises the pin. A git hash would lose that.
  source  = "terraform-aws-modules/vpc/aws"
  version = "~> 6.9"

  name = var.cluster_name
  cidr = var.vpc_cidr
  azs  = local.azs

  private_subnets = [for i, _ in local.azs : cidrsubnet(var.vpc_cidr, 4, i)]
  public_subnets  = [for i, _ in local.azs : cidrsubnet(var.vpc_cidr, 8, i + 48)]

  # One NAT gateway keeps a lab affordable. Production would use one per AZ.
  enable_nat_gateway = true
  single_nat_gateway = true

  enable_flow_log                                 = true
  create_flow_log_cloudwatch_log_group            = true
  create_flow_log_cloudwatch_iam_role             = true
  flow_log_cloudwatch_log_group_retention_in_days = 30

  # Tell the load balancer controller where internet-facing and internal LBs go.
  public_subnet_tags  = { "kubernetes.io/role/elb" = 1 }
  private_subnet_tags = { "kubernetes.io/role/internal-elb" = 1 }
}

module "eks" {
  # checkov:skip=CKV_TF_1: Registry module pinned to a minor range; Dependabot raises the pin. A git hash would lose that.
  source  = "terraform-aws-modules/eks/aws"
  version = "~> 21.30"

  name               = var.cluster_name
  kubernetes_version = var.kubernetes_version

  # API reachable from the CIDRs you list, and privately from inside the VPC.
  endpoint_public_access       = true
  endpoint_public_access_cidrs = var.api_allowed_cidrs
  endpoint_private_access      = true

  # Auto Mode: AWS manages nodes (Karpenter), EBS volumes and load balancers.
  compute_config = {
    enabled    = true
    node_pools = ["general-purpose", "system"]
  }

  # Whoever applies this can use kubectl right away; add more access entries as needed.
  enable_cluster_creator_admin_permissions = true

  enabled_log_types = ["api", "audit", "authenticator", "controllerManager", "scheduler"]

  vpc_id     = module.vpc.vpc_id
  subnet_ids = module.vpc.private_subnets
}
