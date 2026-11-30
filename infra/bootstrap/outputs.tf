output "state_bucket" {
  value = aws_s3_bucket.state.bucket
}

output "ecr_repositories" {
  value = { for k, r in aws_ecr_repository.svc : k => r.repository_url }
}

output "ecr_registry" {
  value = "${local.account_id}.dkr.ecr.${var.region}.amazonaws.com"
}

output "hosted_zone_id" {
  value = aws_route53_zone.main.zone_id
}

output "certificate_arn" {
  value = aws_acm_certificate_validation.app.certificate_arn
}

output "hosted_zone_name_servers" {
  value = aws_route53_zone.main.name_servers
}

# These go into GitHub repository variables (not secrets: an ARN is not a credential)
output "github_role_arns" {
  value = {
    AWS_ROLE_ECR_PUSH = aws_iam_role.ecr_push.arn
    AWS_ROLE_TF_PLAN  = aws_iam_role.tf_plan.arn
    AWS_ROLE_TF_APPLY = aws_iam_role.tf_apply.arn
    AWS_ROLE_DEPLOY   = aws_iam_role.deploy.arn
  }
}
