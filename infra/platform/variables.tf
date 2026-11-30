variable "region" {
  type    = string
  default = "eu-central-1"
}

variable "project" {
  description = "Name prefix. Every IAM role created here must start with it (the CI apply role may manage only <project>-* IAM objects)."
  type        = string
  default     = "retail-hovik"
}

variable "kubernetes_version" {
  type    = string
  default = "1.34"
}

variable "vpc_cidr" {
  type    = string
  default = "10.20.0.0/16"
}

variable "app_namespace" {
  description = "Kubernetes namespace of the application"
  type        = string
  default     = "retail"
}

variable "admin_principal_arns" {
  description = "Humans who get cluster-admin in EKS"
  type        = list(string)
  default     = ["arn:aws:iam::452183714679:user/hovik-admin"]
}
