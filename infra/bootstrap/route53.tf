# The zone was created by hand first, because its NS records had to be added
# to the parent zone (wandai.am, DNS hosted at the registrar name.am) for delegation. Importing it
# (instead of creating it) keeps those NS records stable. prevent_destroy
# guards against losing them.

import {
  to = aws_route53_zone.main
  id = var.hosted_zone_id
}

resource "aws_route53_zone" "main" {
  name    = var.domain
  comment = "Retail store final project, delegated from wandai.am"

  lifecycle {
    prevent_destroy = true
  }
}
