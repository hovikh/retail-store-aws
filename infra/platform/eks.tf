# EKS in Auto Mode: AWS runs the nodes (Karpenter-based), the ALB controller,
# the EBS CSI driver and the Pod Identity agent for us.

data "aws_iam_role" "ci" {
  for_each = toset(["tf-apply", "tf-plan", "deploy"])
  name     = "gha-${var.project}-${each.key}"
}

locals {
  eks_policy = "arn:aws:eks::aws:cluster-access-policy"

  human_admins = {
    for i, arn in var.admin_principal_arns : "admin-${i}" => {
      principal_arn = arn
      policy_associations = {
        admin = {
          policy_arn   = "${local.eks_policy}/AmazonEKSClusterAdminPolicy"
          access_scope = { type = "cluster" }
        }
      }
    }
  }

  ci_access = {
    # Terraform creates cluster-wide objects (namespace, IngressClass) via Helm
    ci-tf-apply = {
      principal_arn = data.aws_iam_role.ci["tf-apply"].arn
      policy_associations = {
        admin = {
          policy_arn   = "${local.eks_policy}/AmazonEKSClusterAdminPolicy"
          access_scope = { type = "cluster" }
        }
      }
    }
    # terraform plan from pull requests: read-only view of the cluster
    ci-tf-plan = {
      principal_arn = data.aws_iam_role.ci["tf-plan"].arn
      policy_associations = {
        view = {
          policy_arn   = "${local.eks_policy}/AmazonEKSAdminViewPolicy"
          access_scope = { type = "cluster" }
        }
      }
    }
    # Application deploys: may change things only inside the app namespace
    ci-deploy = {
      principal_arn = data.aws_iam_role.ci["deploy"].arn
      policy_associations = {
        edit = {
          policy_arn = "${local.eks_policy}/AmazonEKSEditPolicy"
          access_scope = {
            type       = "namespace"
            namespaces = [var.app_namespace]
          }
        }
      }
    }
  }
}

module "eks" {
  source  = "terraform-aws-modules/eks/aws"
  version = "~> 21.0"

  name               = var.project
  kubernetes_version = var.kubernetes_version

  # API reachable from GitHub Actions runners; authentication is still IAM
  endpoint_public_access = true

  compute_config = {
    enabled    = true
    node_pools = ["general-purpose", "system"]
  }

  vpc_id     = module.vpc.vpc_id
  subnet_ids = module.vpc.private_subnets

  # Kubernetes secrets are encrypted by EKS's default envelope encryption
  # (AWS-owned key); a customer KMS key would cost $1/month and add key-policy
  # management for every identity that runs Terraform.
  create_kms_key    = false
  encryption_config = null

  # Control plane logs to CloudWatch are switched off to save free-plan credits
  enabled_log_types           = []
  create_cloudwatch_log_group = false

  # Access is listed explicitly instead of "whoever created the cluster"
  enable_cluster_creator_admin_permissions = false
  access_entries                           = merge(local.human_admins, local.ci_access)
}
