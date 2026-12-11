output "kubeconfig_path" {
  description = "Path of the generated kubeconfig"
  value       = module.cluster.kubeconfig_path
}

locals {
  port_suffix = var.http_port == 80 ? "" : ":${var.http_port}"
}

output "urls" {
  description = "Service URLs, all routed through the Gateway (Envoy) on the HTTP port"
  value = {
    housing_api = "http://housing.${var.base_domain}${local.port_suffix}/docs"
    grafana     = "http://grafana.${var.base_domain}${local.port_suffix}"
    prometheus  = "http://prometheus.${var.base_domain}${local.port_suffix}"
    argocd      = "http://argocd.${var.base_domain}${local.port_suffix}"
    rollouts    = "http://rollouts.${var.base_domain}${local.port_suffix}"
    mlflow      = "http://mlflow.${var.base_domain}${local.port_suffix}"
  }
}

output "argocd_admin_password_cmd" {
  description = "Command that prints the initial Argo CD admin password"
  value       = "kubectl -n argocd get secret argocd-initial-admin-secret -o jsonpath='{.data.password}' | base64 -d"
}
