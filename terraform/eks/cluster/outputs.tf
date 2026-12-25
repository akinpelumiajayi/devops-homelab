# Read by the platform stage through terraform_remote_state.

output "region" {
  description = "AWS region of the cluster"
  value       = var.region
}

output "cluster_name" {
  description = "EKS cluster name"
  value       = module.eks.cluster_name
}

output "cluster_endpoint" {
  description = "Kubernetes API address"
  value       = module.eks.cluster_endpoint
}

output "cluster_certificate_authority_data" {
  description = "Base64 CA that signs the API server certificate (public, not a secret)"
  value       = module.eks.cluster_certificate_authority_data
}

output "kubeconfig_command" {
  description = "Adds the cluster to your kubeconfig"
  value       = "aws eks update-kubeconfig --region ${var.region} --name ${module.eks.cluster_name}"
}
