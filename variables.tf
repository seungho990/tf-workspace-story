variable "project" {
  type = string

  validation {
    condition     = can(regex("^[a-z0-9-]{3,20}$", var.project))
    error_message = "Invalid project name."
  }
}

variable "region" {
  type    = string
  default = "ap-northeast-2"
}

variable "env" {
  type = string

  validation {
    condition     = contains(["dev", "prod"], var.env)
    error_message = "env must be dev or prod."
  }
}

variable "bucket_names" {
  type = list(string)
}

variable "versioning" {
  type    = bool
  default = false
}

variable "extra_tags" {
  type    = map(string)
  default = {}
}
