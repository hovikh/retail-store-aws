# TLS certificate for the store, https://retail.wandai.am.
# It lives in the bootstrap stack (next to the zone), not in the platform:
# the platform is destroyed when idle, and re-validating a certificate on
# every apply would only slow things down. ACM public certificates are free
# and are renewed by AWS automatically as long as the validation record exists.

resource "aws_acm_certificate" "app" {
  domain_name       = var.domain
  validation_method = "DNS"

  lifecycle {
    create_before_destroy = true
  }
}

resource "aws_route53_record" "cert_validation" {
  for_each = {
    for o in aws_acm_certificate.app.domain_validation_options : o.domain_name => o
  }

  zone_id         = aws_route53_zone.main.zone_id
  name            = each.value.resource_record_name
  type            = each.value.resource_record_type
  records         = [each.value.resource_record_value]
  ttl             = 300
  allow_overwrite = true
}

# Waits until ACM has seen the record and issued the certificate
resource "aws_acm_certificate_validation" "app" {
  certificate_arn         = aws_acm_certificate.app.arn
  validation_record_fqdns = [for r in aws_route53_record.cert_validation : r.fqdn]
}

# Read by deploy/deploy.sh: host name for the Ingress, the certificate for the
# ALB, and the zone where the deploy creates the alias record to the ALB.
resource "aws_ssm_parameter" "domain" {
  name        = "/${var.project}/domain"
  description = "Public domain of the store: name, Route53 zone, ACM certificate (JSON)"
  type        = "String"
  value = jsonencode({
    domain         = var.domain
    hostedZoneId   = aws_route53_zone.main.zone_id
    certificateArn = aws_acm_certificate_validation.app.certificate_arn
  })
}
