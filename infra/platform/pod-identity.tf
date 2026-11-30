# EKS Pod Identity: a Kubernetes service account is mapped to an IAM role.
# Only the two services that call AWS APIs get a role, each limited to its own
# resource. catalog, checkout and ui have no AWS permissions at all.

data "aws_iam_policy_document" "pod_trust" {
  statement {
    actions = ["sts:AssumeRole", "sts:TagSession"]
    principals {
      type        = "Service"
      identifiers = ["pods.eks.amazonaws.com"]
    }
  }
}

########################################
# cart -> its DynamoDB table only
########################################

resource "aws_iam_role" "carts" {
  name               = "${var.project}-carts"
  assume_role_policy = data.aws_iam_policy_document.pod_trust.json
}

data "aws_iam_policy_document" "carts" {
  statement {
    sid = "CartsTable"
    actions = [
      "dynamodb:BatchGetItem",
      "dynamodb:BatchWriteItem",
      "dynamodb:DeleteItem",
      "dynamodb:DescribeTable",
      "dynamodb:GetItem",
      "dynamodb:PutItem",
      "dynamodb:Query",
      "dynamodb:Scan",
      "dynamodb:UpdateItem",
    ]
    resources = [
      aws_dynamodb_table.carts.arn,
      "${aws_dynamodb_table.carts.arn}/index/*",
    ]
  }
}

resource "aws_iam_role_policy" "carts" {
  name   = "dynamodb-carts"
  role   = aws_iam_role.carts.id
  policy = data.aws_iam_policy_document.carts.json
}

resource "aws_eks_pod_identity_association" "carts" {
  cluster_name    = module.eks.cluster_name
  namespace       = var.app_namespace
  service_account = "carts"
  role_arn        = aws_iam_role.carts.arn
}

########################################
# orders -> send to its SQS queue only
########################################

resource "aws_iam_role" "orders" {
  name               = "${var.project}-orders"
  assume_role_policy = data.aws_iam_policy_document.pod_trust.json
}

data "aws_iam_policy_document" "orders" {
  statement {
    sid = "OrdersEventsQueue"
    actions = [
      "sqs:GetQueueAttributes",
      "sqs:GetQueueUrl",
      "sqs:SendMessage",
    ]
    resources = [aws_sqs_queue.orders_events.arn]
  }
}

resource "aws_iam_role_policy" "orders" {
  name   = "sqs-orders-events"
  role   = aws_iam_role.orders.id
  policy = data.aws_iam_policy_document.orders.json
}

resource "aws_eks_pod_identity_association" "orders" {
  cluster_name    = module.eks.cluster_name
  namespace       = var.app_namespace
  service_account = "orders"
  role_arn        = aws_iam_role.orders.arn
}
