variable "region" {
  description = "AWS region for everything in this project"
  type        = string
  default     = "eu-central-1"
}

variable "project" {
  description = "Name prefix for all resources. Platform IAM roles must start with it; CI may only manage IAM under this prefix."
  type        = string
  default     = "retail-hovik"
}

variable "github_repo" {
  description = "owner/name of the GitHub repository allowed to assume the CI roles"
  type        = string
  default     = "hovikh/retail-store-aws"
}

variable "github_owner_id" {
  description = "Immutable numeric ID of the repository owner (gh api users/<owner> -q .id)"
  type        = string
  default     = "163982275"
}

variable "github_repo_id" {
  description = "Immutable numeric ID of the repository (gh api repos/<owner>/<repo> -q .id)"
  type        = string
  default     = "1477522890"
}

variable "domain" {
  description = "Public hosted zone delegated to this account"
  type        = string
  default     = "retail.wandai.am"
}

variable "hosted_zone_id" {
  description = "ID of the hosted zone created by hand before Terraform (it is imported, not created, so its NS records never change)"
  type        = string
}

variable "services" {
  description = "Application services that get an ECR repository"
  type        = list(string)
  default     = ["ui", "catalog", "cart", "checkout", "orders"]
}
