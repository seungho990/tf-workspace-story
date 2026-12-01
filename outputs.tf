output "workspace" {
  value = terraform.workspace
}

output "bucket_names" {
  value = [for b in aws_s3_bucket.this : b.bucket]
}

output "versioning_enabled" {
  value = var.versioning
}
