# The state bucket is created by this very stack, so the very first apply ran
# with local state and was then moved here with: terraform init -migrate-state

terraform {
  backend "s3" {
    bucket       = "retail-hovik-tfstate-452183714679"
    key          = "bootstrap/terraform.tfstate"
    region       = "eu-central-1"
    encrypt      = true
    use_lockfile = true
  }
}
