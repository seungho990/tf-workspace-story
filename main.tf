resource "aws_s3_bucket" "this" {
  for_each = toset(var.bucket_names)

  bucket        = "${local.name_prefix}-${each.key}"
  force_destroy = true
  tags          = local.common_tags

  lifecycle {
    precondition {
      condition     = var.env == terraform.workspace
      error_message = "Workspace and tfvars environment do not match."
    }
  }
}

resource "aws_s3_bucket_versioning" "this" {
  for_each = var.versioning ? toset(var.bucket_names) : toset([])

  bucket = aws_s3_bucket.this[each.key].id

  versioning_configuration {
    status = "Enabled"
  }
}
