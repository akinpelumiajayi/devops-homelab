# The same platform as the kind lab, on Amazon EKS.
#
# Only the cluster layer changes: a VPC and an EKS cluster in Auto Mode (AWS runs the
# nodes, EBS storage and load balancers) replace the kind module. The platform module
# is shared as-is, switched to loadBalancer mode so Envoy gets an NLB instead of a
# host port. Everything above it (Argo CD, the canary, Kyverno, Sealed Secrets,
# MLflow, monitoring) is the same code that CI tests on kind.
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

provider "kubernetes" {
  host                   = module.eks.cluster_endpoint
  cluster_ca_certificate = base64decode(module.eks.cluster_certificate_authority_data)

  exec {
    api_version = "client.authentication.k8s.io/v1beta1"
    command     = "aws"
    args        = ["eks", "get-token", "--cluster-name", module.eks.cluster_name, "--region", var.region]
  }
}

provider "helm" {
  kubernetes = {
    host                   = module.eks.cluster_endpoint
    cluster_ca_certificate = base64decode(module.eks.cluster_certificate_authority_data)
    exec = {
      api_version = "client.authentication.k8s.io/v1beta1"
      command     = "aws"
      args        = ["eks", "get-token", "--cluster-name", module.eks.cluster_name, "--region", var.region]
    }
  }
}

# Auto Mode ships the EBS driver but no StorageClass. Loki, Tempo and MLflow need a
# default one for their volumes.
resource "kubernetes_storage_class_v1" "gp3" {
  metadata {
    name = "gp3"
    annotations = {
      "storageclass.kubernetes.io/is-default-class" = "true"
    }
  }

  storage_provisioner    = "ebs.csi.eks.amazonaws.com"
  volume_binding_mode    = "WaitForFirstConsumer"
  reclaim_policy         = "Delete"
  allow_volume_expansion = true

  parameters = {
    type      = "gp3"
    encrypted = "true"
  }
}

# The class the MLflow backup claim asks for (on kind it is a folder on the host). Retain
# keeps the EBS volume, and so the backups, if the claim is deleted. Delete the volume in
# EC2 when you are done with it, or it keeps billing.
resource "kubernetes_storage_class_v1" "backups" {
  metadata {
    name = "homelab-backups"
  }

  storage_provisioner    = "ebs.csi.eks.amazonaws.com"
  volume_binding_mode    = "WaitForFirstConsumer"
  reclaim_policy         = "Retain"
  allow_volume_expansion = true

  parameters = {
    type      = "gp3"
    encrypted = "true"
  }
}

module "platform" {
  source = "../modules/platform"

  base_domain            = var.base_domain
  grafana_admin_password = var.grafana_admin_password
  gitops_repo_url        = var.gitops_repo_url
  gitops_revision        = var.gitops_revision
  sealing_key_dir        = pathexpand(var.sealing_key_dir)
  ca_dir                 = pathexpand(var.ca_dir)

  # Envoy behind an internet-facing NLB provisioned by Auto Mode.
  edge_mode                = "loadBalancer"
  edge_load_balancer_class = "eks.amazonaws.com/nlb"
  edge_service_annotations = {
    "service.beta.kubernetes.io/aws-load-balancer-scheme" = "internet-facing"
  }

  # EKS kubelets serve certificates metrics-server can verify.
  metrics_server_insecure_tls = false

  depends_on = [module.eks, kubernetes_storage_class_v1.gp3, kubernetes_storage_class_v1.backups]
}
