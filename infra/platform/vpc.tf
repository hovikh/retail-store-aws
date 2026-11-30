data "aws_availability_zones" "available" {
  state = "available"
}

locals {
  azs = slice(data.aws_availability_zones.available.names, 0, 2)

  # 10.20.0.0/20, 10.20.16.0/20 : private (nodes, pods, databases)
  # 10.20.48.0/24, 10.20.49.0/24 : public  (ALB, NAT gateway)
  private_subnets = [for i, _ in local.azs : cidrsubnet(var.vpc_cidr, 4, i)]
  public_subnets  = [for i, _ in local.azs : cidrsubnet(var.vpc_cidr, 8, 48 + i)]
}

module "vpc" {
  source  = "terraform-aws-modules/vpc/aws"
  version = "~> 6.0"

  name = var.project
  cidr = var.vpc_cidr
  azs  = local.azs

  private_subnets = local.private_subnets
  public_subnets  = local.public_subnets

  # One NAT gateway for both AZs: not highly available, but half the price.
  # Nodes need outbound internet only to pull public base images and reach AWS APIs.
  enable_nat_gateway = true
  single_nat_gateway = true

  # EKS Auto Mode finds subnets for load balancers by these tags
  public_subnet_tags = {
    "kubernetes.io/role/elb" = "1"
  }
  private_subnet_tags = {
    "kubernetes.io/role/internal-elb" = "1"
  }
}
