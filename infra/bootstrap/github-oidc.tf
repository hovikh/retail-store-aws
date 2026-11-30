# GitHub Actions logs in to AWS with short-lived OIDC tokens: no access keys
# are stored in GitHub. Each pipeline job gets its own role with only what it needs.
#
# Naming: these CI roles are called "gha-<project>-*", while roles created by
# the platform stack are "<project>-*". The apply role may manage only
# "<project>-*" IAM objects, so CI can never edit its own permissions.

# GitHub puts immutable numeric IDs into the OIDC "sub" claim:
#   repo:<owner>@<owner_id>/<repo>@<repo_id>:ref:refs/heads/main
# Matching on the IDs (not only the names) means that if this repository were
# ever deleted and someone re-created one with the same name, their workflows
# still could not assume our roles.

locals {
  oidc_host  = "token.actions.githubusercontent.com"
  gh_owner   = split("/", var.github_repo)[0]
  gh_name    = split("/", var.github_repo)[1]
  sub_prefix = "repo:${local.gh_owner}@${var.github_owner_id}/${local.gh_name}@${var.github_repo_id}"
  sub_main   = "${local.sub_prefix}:ref:refs/heads/main"
  sub_any    = "${local.sub_prefix}:*"

  ecr_repo_arns = [for r in aws_ecr_repository.svc : r.arn]
}

resource "aws_iam_openid_connect_provider" "github" {
  url            = "https://${local.oidc_host}"
  client_id_list = ["sts.amazonaws.com"]
}

# Trust: only workflows running on the main branch of our repo.
data "aws_iam_policy_document" "trust_main" {
  statement {
    actions = ["sts:AssumeRoleWithWebIdentity"]
    principals {
      type        = "Federated"
      identifiers = [aws_iam_openid_connect_provider.github.arn]
    }
    condition {
      test     = "StringEquals"
      variable = "${local.oidc_host}:aud"
      values   = ["sts.amazonaws.com"]
    }
    condition {
      test     = "StringEquals"
      variable = "${local.oidc_host}:sub"
      values   = [local.sub_main]
    }
  }
}

# Trust: any branch or pull request of our repo (used only by read-only roles).
data "aws_iam_policy_document" "trust_repo" {
  statement {
    actions = ["sts:AssumeRoleWithWebIdentity"]
    principals {
      type        = "Federated"
      identifiers = [aws_iam_openid_connect_provider.github.arn]
    }
    condition {
      test     = "StringEquals"
      variable = "${local.oidc_host}:aud"
      values   = ["sts.amazonaws.com"]
    }
    condition {
      test     = "StringLike"
      variable = "${local.oidc_host}:sub"
      values   = [local.sub_any]
    }
  }
}

########################################
# 1. Build: push images to our ECR repos only
########################################

resource "aws_iam_role" "ecr_push" {
  name               = "gha-${var.project}-ecr-push"
  description        = "GitHub Actions (main): push images to the project ECR repositories"
  assume_role_policy = data.aws_iam_policy_document.trust_main.json
}

data "aws_iam_policy_document" "ecr_push" {
  statement {
    sid       = "EcrLogin"
    actions   = ["ecr:GetAuthorizationToken"]
    resources = ["*"] # this action does not support resource-level permissions
  }
  statement {
    sid = "PushToProjectRepos"
    actions = [
      "ecr:BatchCheckLayerAvailability",
      "ecr:BatchGetImage",
      "ecr:CompleteLayerUpload",
      "ecr:DescribeImages",
      "ecr:GetDownloadUrlForLayer",
      "ecr:InitiateLayerUpload",
      "ecr:PutImage",
      "ecr:UploadLayerPart",
    ]
    resources = local.ecr_repo_arns
  }
}

resource "aws_iam_role_policy" "ecr_push" {
  name   = "ecr-push"
  role   = aws_iam_role.ecr_push.id
  policy = data.aws_iam_policy_document.ecr_push.json
}

########################################
# 2. Terraform plan: read-only, allowed from pull requests
########################################

resource "aws_iam_role" "tf_plan" {
  name               = "gha-${var.project}-tf-plan"
  description        = "GitHub Actions (any branch/PR): terraform plan, read-only"
  assume_role_policy = data.aws_iam_policy_document.trust_repo.json
}

resource "aws_iam_role_policy_attachment" "tf_plan_readonly" {
  role       = aws_iam_role.tf_plan.name
  policy_arn = "arn:aws:iam::aws:policy/ReadOnlyAccess"
}

# plan takes a state lock, which means writing a *.tflock object
data "aws_iam_policy_document" "tf_plan_lock" {
  statement {
    sid       = "StateLockFile"
    actions   = ["s3:PutObject", "s3:DeleteObject"]
    resources = ["${aws_s3_bucket.state.arn}/*.tflock"]
  }
}

resource "aws_iam_role_policy" "tf_plan_lock" {
  name   = "state-lock"
  role   = aws_iam_role.tf_plan.id
  policy = data.aws_iam_policy_document.tf_plan_lock.json
}

########################################
# 3. Terraform apply: main branch only
########################################
# PowerUserAccess covers every service except IAM. IAM is added back only for
# objects named "<project>-*" (the roles the platform stack creates for EKS,
# nodes and pods), plus the few account-level IAM calls EKS needs.

resource "aws_iam_role" "tf_apply" {
  name                 = "gha-${var.project}-tf-apply"
  description          = "GitHub Actions (main): terraform apply/destroy of the platform stack"
  assume_role_policy   = data.aws_iam_policy_document.trust_main.json
  max_session_duration = 7200 # EKS create/destroy can take longer than 1h in total
}

resource "aws_iam_role_policy_attachment" "tf_apply_poweruser" {
  role       = aws_iam_role.tf_apply.name
  policy_arn = "arn:aws:iam::aws:policy/PowerUserAccess"
}

data "aws_iam_policy_document" "tf_apply_iam" {
  statement {
    sid = "ReadIam"
    actions = [
      "iam:Get*",
      "iam:List*",
    ]
    resources = ["*"]
  }

  statement {
    sid     = "ManageProjectIam"
    actions = ["iam:*"]
    resources = [
      "arn:aws:iam::${local.account_id}:role/${var.project}-*",
      "arn:aws:iam::${local.account_id}:policy/${var.project}-*",
      "arn:aws:iam::${local.account_id}:instance-profile/${var.project}-*",
    ]
  }

  statement {
    sid       = "EksOidcProvider"
    actions   = ["iam:CreateOpenIDConnectProvider", "iam:DeleteOpenIDConnectProvider", "iam:TagOpenIDConnectProvider", "iam:UpdateOpenIDConnectProviderThumbprint"]
    resources = ["arn:aws:iam::${local.account_id}:oidc-provider/oidc.eks.${var.region}.amazonaws.com/*"]
  }

  statement {
    sid       = "ServiceLinkedRoles"
    actions   = ["iam:CreateServiceLinkedRole"]
    resources = ["arn:aws:iam::${local.account_id}:role/aws-service-role/*"]
  }
}

resource "aws_iam_role_policy" "tf_apply_iam" {
  name   = "project-iam"
  role   = aws_iam_role.tf_apply.id
  policy = data.aws_iam_policy_document.tf_apply_iam.json
}

########################################
# 4. Deploy: helm into EKS, main branch only
########################################
# AWS side only lets it find the cluster. What it may do inside Kubernetes is
# decided by the EKS access entry the platform stack creates for this role.

resource "aws_iam_role" "deploy" {
  name               = "gha-${var.project}-deploy"
  description        = "GitHub Actions (main): helm deploy into the project EKS cluster"
  assume_role_policy = data.aws_iam_policy_document.trust_main.json
}

data "aws_iam_policy_document" "deploy" {
  statement {
    sid       = "DescribeProjectCluster"
    actions   = ["eks:DescribeCluster"]
    resources = ["arn:aws:eks:${var.region}:${local.account_id}:cluster/${var.project}*"]
  }
  statement {
    sid       = "ReadAppSettings"
    actions   = ["ssm:GetParameter"]
    resources = ["arn:aws:ssm:${var.region}:${local.account_id}:parameter/${var.project}/*"]
  }

  # The ALB is created by Kubernetes, so its DNS name is known only after the
  # deploy. The deploy then points retail.wandai.am at it. It may only UPSERT
  # an A record with exactly that name, in our zone.
  statement {
    sid       = "FindAlb"
    actions   = ["elasticloadbalancing:DescribeLoadBalancers"]
    resources = ["*"] # Describe* calls do not support resource-level permissions
  }
  statement {
    sid       = "AliasRecordForStore"
    actions   = ["route53:ChangeResourceRecordSets"]
    resources = [aws_route53_zone.main.arn]
    condition {
      test     = "ForAllValues:StringEquals"
      variable = "route53:ChangeResourceRecordSetsNormalizedRecordNames"
      values   = [lower(var.domain)]
    }
    condition {
      test     = "ForAllValues:StringEquals"
      variable = "route53:ChangeResourceRecordSetsRecordTypes"
      values   = ["A"]
    }
    condition {
      test     = "ForAllValues:StringEquals"
      variable = "route53:ChangeResourceRecordSetsActions"
      values   = ["UPSERT"]
    }
  }
}

resource "aws_iam_role_policy" "deploy" {
  name   = "deploy"
  role   = aws_iam_role.deploy.id
  policy = data.aws_iam_policy_document.deploy.json
}
