module "cluster" {
  source = "./modules/kind-cluster"

  name               = var.cluster_name
  kubernetes_version = var.kubernetes_version
  worker_count       = var.worker_count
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

  depends_on = [module.cluster]
}
