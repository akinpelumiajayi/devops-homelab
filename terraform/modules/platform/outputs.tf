output "chart_versions" {
  description = "Pinned Helm chart versions installed by this module"
  value       = local.charts
}
