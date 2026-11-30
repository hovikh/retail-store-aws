# Everything the application deploy needs, except secrets, is published to
# SSM Parameter Store. The deploy pipeline reads this one parameter instead of
# reading Terraform state (which contains the database passwords).

locals {
  app_settings = {
    region        = var.region
    namespace     = var.app_namespace
    catalogDb     = aws_db_instance.catalog.endpoint # host:port
    ordersDb      = aws_db_instance.orders.endpoint  # host:port
    checkoutRedis = "${aws_elasticache_replication_group.checkout.primary_endpoint_address}:6379"
    cartsTable    = aws_dynamodb_table.carts.name
    ordersQueue   = aws_sqs_queue.orders_events.name
  }
}

resource "aws_ssm_parameter" "app_settings" {
  name        = "/${var.project}/app-settings"
  description = "Non-secret endpoints for the application deploy (JSON)"
  type        = "String"
  value       = jsonencode(local.app_settings)
}

output "cluster_name" {
  value = module.eks.cluster_name
}

output "app_settings" {
  value = local.app_settings
}

output "kubeconfig_command" {
  value = "aws eks update-kubeconfig --region ${var.region} --name ${module.eks.cluster_name}"
}
