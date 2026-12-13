output "cluster_name" {
  description = "EKS cluster name"
  value       = module.eks.cluster_name
}

output "kubeconfig_command" {
  description = "Adds the cluster to your kubeconfig"
  value       = "aws eks update-kubeconfig --region ${var.region} --name ${module.eks.cluster_name}"
}

output "gateway_hostname_command" {
  description = "Prints the NLB hostname to point *.<base_domain> at (CNAME)"
  value       = "kubectl -n envoy-gateway-system get svc -l gateway.envoyproxy.io/owning-gateway-name=edge -o jsonpath='{.items[0].status.loadBalancer.ingress[0].hostname}'"
}

output "urls" {
  description = "Service URLs once DNS points at the Gateway"
  value = {
    housing_api = "http://housing.${var.base_domain}/docs"
    grafana     = "http://grafana.${var.base_domain}"
    argocd      = "http://argocd.${var.base_domain}"
    rollouts    = "http://rollouts.${var.base_domain}"
    mlflow      = "http://mlflow.${var.base_domain}"
  }
}
