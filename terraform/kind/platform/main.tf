# Stage 2 of 2 for the kind lab: everything that runs inside the cluster.
#
# Apply ../cluster first (make up does both, in order). This root has its own state and
# reaches the cluster through stage 1's outputs, so by the time its providers are
# configured the API address and credentials are real values, never "known after apply".

data "terraform_remote_state" "cluster" {
  backend = "local"
  config = {
    path = var.cluster_state_path
  }
}

locals {
  cluster = data.terraform_remote_state.cluster.outputs
}

provider "helm" {
  kubernetes = {
    host                   = local.cluster.endpoint
    cluster_ca_certificate = local.cluster.cluster_ca_certificate
    client_certificate     = local.cluster.client_certificate
    client_key             = local.cluster.client_key
  }
}

provider "kubernetes" {
  host                   = local.cluster.endpoint
  cluster_ca_certificate = local.cluster.cluster_ca_certificate
  client_certificate     = local.cluster.client_certificate
  client_key             = local.cluster.client_key
}

module "platform" {
  source = "../../modules/platform"

  base_domain            = var.base_domain
  grafana_admin_password = var.grafana_admin_password
  gitops_repo_url        = var.gitops_repo_url
  gitops_revision        = var.gitops_revision
  sealing_key_dir        = pathexpand(var.sealing_key_dir)
  ca_dir                 = pathexpand(var.ca_dir)
  https_port             = local.cluster.https_port
  backup_node_path       = local.cluster.backup_node_path
}
