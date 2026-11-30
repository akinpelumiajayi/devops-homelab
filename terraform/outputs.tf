output "kubeconfig_path" {
  description = "Path of the generated kubeconfig"
  value       = module.cluster.kubeconfig_path
}

output "urls" {
  description = "Service URLs, all routed through ingress-nginx on port 80"
  value = {
    housing_api = "http://housing.${var.base_domain}/docs"
    grafana     = "http://grafana.${var.base_domain}"
    prometheus  = "http://prometheus.${var.base_domain}"
    argocd      = "http://argocd.${var.base_domain}"
    rollouts    = "http://rollouts.${var.base_domain}"
  }
}

output "argocd_admin_password_cmd" {
  description = "Command that prints the initial Argo CD admin password"
  value       = "kubectl -n argocd get secret argocd-initial-admin-secret -o jsonpath='{.data.password}' | base64 -d"
}
