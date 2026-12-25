output "bucket" {
  description = "State bucket name. Set it as state_bucket in ../platform/terraform.tfvars."
  value       = aws_s3_bucket.state.bucket
}

output "backend_config" {
  description = "Shared backend settings for the EKS stages: terraform output -raw backend_config > ../backend.hcl"
  value       = <<-EOT
    bucket       = "${aws_s3_bucket.state.bucket}"
    region       = "${var.region}"
    encrypt      = true
    kms_key_id   = "${aws_kms_key.state.arn}"
    use_lockfile = true
  EOT
}
