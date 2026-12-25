# Run once per AWS account, before the EKS stages: the S3 bucket that holds their state.
#
# The cluster and platform stages keep state here, not on a laptop, so it survives a
# lost machine, is shared with teammates and CI, and is locked during an apply (S3 native
# lock files). This root cannot store its own state in a bucket it creates, so its state
# stays local; it only ever holds this one bucket, which is easy to import again.
#
#   terraform init && terraform apply
#   terraform output -raw backend_config > ../backend.hcl

provider "aws" {
  region = var.region

  default_tags {
    tags = var.tags
  }
}

data "aws_caller_identity" "current" {}

locals {
  # Bucket names are global across AWS. The account ID keeps this one unique.
  bucket = "${var.bucket_prefix}-${data.aws_caller_identity.current.account_id}-${var.region}"
}

resource "aws_s3_bucket" "state" {
  # checkov:skip=CKV_AWS_144: Cross-region replication doubles cost for a lab; versioning covers a bad write.
  # checkov:skip=CKV_AWS_18: Access logging needs a second bucket; CloudTrail records the API calls.
  # checkov:skip=CKV2_AWS_62: Nothing consumes events from a state bucket.
  bucket = local.bucket

  # Losing this bucket loses track of everything the EKS stages created.
  lifecycle {
    prevent_destroy = true
  }
}

resource "aws_s3_bucket_versioning" "state" {
  bucket = aws_s3_bucket.state.id

  versioning_configuration {
    status = "Enabled"
  }
}

resource "aws_s3_bucket_server_side_encryption_configuration" "state" {
  bucket = aws_s3_bucket.state.id

  rule {
    apply_server_side_encryption_by_default {
      sse_algorithm     = "aws:kms"
      kms_master_key_id = aws_kms_key.state.arn
    }
    bucket_key_enabled = true
  }
}

# State holds secrets (client keys, the Grafana password), so it gets its own key.
resource "aws_kms_key" "state" {
  description             = "Encrypts the devops-homelab Terraform state"
  enable_key_rotation     = true
  deletion_window_in_days = 30
  policy                  = data.aws_iam_policy_document.kms.json
}

# AWS's default key policy, written out: the account (through IAM) administers the key.
# In a key policy, resources = ["*"] means "this key", nothing wider.
data "aws_iam_policy_document" "kms" {
  # checkov:skip=CKV_AWS_109: Key policy; "*" is this key only, and IAM policies decide who in the account may use it.
  # checkov:skip=CKV_AWS_111: Key policy; "*" is this key only, and IAM policies decide who in the account may use it.
  # checkov:skip=CKV_AWS_356: Key policy; "*" is this key only, and IAM policies decide who in the account may use it.
  statement {
    sid       = "AccountAdministers"
    actions   = ["kms:*"]
    resources = ["*"]

    principals {
      type        = "AWS"
      identifiers = ["arn:aws:iam::${data.aws_caller_identity.current.account_id}:root"]
    }
  }
}

resource "aws_kms_alias" "state" {
  name          = "alias/${var.bucket_prefix}"
  target_key_id = aws_kms_key.state.key_id
}

resource "aws_s3_bucket_public_access_block" "state" {
  bucket = aws_s3_bucket.state.id

  block_public_acls       = true
  block_public_policy     = true
  ignore_public_acls      = true
  restrict_public_buckets = true
}

resource "aws_s3_bucket_ownership_controls" "state" {
  bucket = aws_s3_bucket.state.id

  rule {
    object_ownership = "BucketOwnerEnforced"
  }
}

# Refuse plain-HTTP access to the state.
resource "aws_s3_bucket_policy" "state" {
  bucket = aws_s3_bucket.state.id
  policy = data.aws_iam_policy_document.tls_only.json

  depends_on = [aws_s3_bucket_public_access_block.state]
}

data "aws_iam_policy_document" "tls_only" {
  statement {
    sid       = "DenyInsecureTransport"
    effect    = "Deny"
    actions   = ["s3:*"]
    resources = [aws_s3_bucket.state.arn, "${aws_s3_bucket.state.arn}/*"]

    principals {
      type        = "*"
      identifiers = ["*"]
    }

    condition {
      test     = "Bool"
      variable = "aws:SecureTransport"
      values   = ["false"]
    }
  }
}

# Old state versions are the undo button; keep them 90 days, then let them go.
resource "aws_s3_bucket_lifecycle_configuration" "state" {
  bucket = aws_s3_bucket.state.id

  rule {
    id     = "expire-old-state-versions"
    status = "Enabled"

    filter {}

    noncurrent_version_expiration {
      noncurrent_days = 90
    }

    abort_incomplete_multipart_upload {
      days_after_initiation = 7
    }
  }

  depends_on = [aws_s3_bucket_versioning.state]
}
