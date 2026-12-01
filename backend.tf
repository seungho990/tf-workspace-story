terraform {
  backend "s3" {
    bucket       = "tfws-1796093726-299-tfstate"
    key          = "story/terraform.tfstate"
    region       = "ap-northeast-2"
    use_lockfile = true
  }
}
