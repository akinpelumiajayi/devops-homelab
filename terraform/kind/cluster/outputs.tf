# Read by the platform stage through terraform_remote_state.

output "cluster_name" {
  description = "Name of the kind cluster"
  value       = var.cluster_name
}

output "kubeconfig_path" {
  description = "Path of the generated kubeconfig"
  value       = module.cluster.kubeconfig_path
}

output "endpoint" {
  description = "Kubernetes API address"
  value       = module.cluster.endpoint
}

output "cluster_ca_certificate" {
  description = "CA that signs the API server certificate"
  value       = module.cluster.cluster_ca_certificate
  sensitive   = true
}

output "client_certificate" {
  description = "Admin client certificate"
  value       = module.cluster.client_certificate
  sensitive   = true
}

output "client_key" {
  description = "Admin client key"
  value       = module.cluster.client_key
  sensitive   = true
}

output "https_port" {
  description = "Host port of the HTTPS entry point. The platform's http->https redirect and URLs use it."
  value       = var.https_port
}

output "backup_node_path" {
  description = "Where the backup folder is mounted on every node"
  value       = "/var/lib/homelab-backups"
}
