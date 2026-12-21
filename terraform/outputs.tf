output "kubeconfig_path" {
  description = "Path of the generated kubeconfig"
  value       = module.cluster.kubeconfig_path
}

locals {
  port_suffix = var.https_port == 443 ? "" : ":${var.https_port}"
}

output "urls" {
  description = "Service URLs, served over HTTPS by the Gateway (Envoy). http:// redirects here."
  value = {
    housing_api = "https://housing.${var.base_domain}${local.port_suffix}/docs"
    grafana     = "https://grafana.${var.base_domain}${local.port_suffix}"
    prometheus  = "https://prometheus.${var.base_domain}${local.port_suffix}"
    argocd      = "https://argocd.${var.base_domain}${local.port_suffix}"
    rollouts    = "https://rollouts.${var.base_domain}${local.port_suffix}"
    mlflow      = "https://mlflow.${var.base_domain}${local.port_suffix}"
  }
}

output "argocd_admin_password_cmd" {
  description = "Command that prints the initial Argo CD admin password"
  value       = "kubectl -n argocd get secret argocd-initial-admin-secret -o jsonpath='{.data.password}' | base64 -d"
}
