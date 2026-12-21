module "cluster" {
  source = "./modules/kind-cluster"

  name         = var.cluster_name
  node_image   = var.node_image
  worker_count = var.worker_count
  http_port    = var.http_port
  https_port   = var.https_port
  backup_dir   = pathexpand(var.backup_dir)
}

provider "helm" {
  kubernetes = {
    host                   = module.cluster.endpoint
    cluster_ca_certificate = module.cluster.cluster_ca_certificate
    client_certificate     = module.cluster.client_certificate
    client_key             = module.cluster.client_key
  }
}

provider "kubernetes" {
  host                   = module.cluster.endpoint
  cluster_ca_certificate = module.cluster.cluster_ca_certificate
  client_certificate     = module.cluster.client_certificate
  client_key             = module.cluster.client_key
}

module "platform" {
  source = "./modules/platform"

  base_domain            = var.base_domain
  grafana_admin_password = var.grafana_admin_password
  gitops_repo_url        = var.gitops_repo_url
  gitops_revision        = var.gitops_revision
  sealing_key_dir        = pathexpand(var.sealing_key_dir)
  ca_dir                 = pathexpand(var.ca_dir)
  https_port             = var.https_port
  backup_node_path       = "/var/lib/homelab-backups"

  depends_on = [module.cluster]
}
