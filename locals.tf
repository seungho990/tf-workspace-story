locals {
  env         = terraform.workspace
  name_prefix = "${var.project}-${local.env}"

  common_tags = merge(
    {
      Project     = var.project
      Environment = local.env
      ManagedBy   = "terraform"
    },
    var.extra_tags
  )
}
