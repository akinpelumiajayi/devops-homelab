# Stage 2 of 2 for EKS: storage classes and the shared platform module.
#
# Apply ../cluster first. This root reads the cluster's outputs from its state in S3,
# so the providers below always point at a cluster that exists. Destroy this stage
# first, too: it deletes the Envoy Service (and with it the NLB) while the cluster can
# still clean up, so nothing is left holding the VPC when ../cluster is destroyed.

data "terraform_remote_state" "cluster" {
  backend = "s3"
  config = {
    bucket = var.state_bucket
    key    = "devops-homelab/eks/cluster.tfstate"
    region = var.region
  }
}

locals {
  cluster = data.terraform_remote_state.cluster.outputs

  # Short-lived token from the AWS CLI on every run; no long-lived credentials in state.
  exec_auth = {
    api_version = "client.authentication.k8s.io/v1beta1"
    command     = "aws"
    args        = ["eks", "get-token", "--cluster-name", local.cluster.cluster_name, "--region", local.cluster.region]
  }
}

provider "kubernetes" {
  host                   = local.cluster.cluster_endpoint
  cluster_ca_certificate = base64decode(local.cluster.cluster_certificate_authority_data)

  exec {
    api_version = local.exec_auth.api_version
    command     = local.exec_auth.command
    args        = local.exec_auth.args
  }
}

provider "helm" {
  kubernetes = {
    host                   = local.cluster.cluster_endpoint
    cluster_ca_certificate = base64decode(local.cluster.cluster_certificate_authority_data)
    exec                   = local.exec_auth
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
  source = "../../modules/platform"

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

  depends_on = [kubernetes_storage_class_v1.gp3, kubernetes_storage_class_v1.backups]
}
