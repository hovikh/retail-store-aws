# Managed data stores, one per service, all in the private subnets.
#   catalog  -> RDS MySQL
#   orders   -> RDS PostgreSQL + SQS queue for order events
#   checkout -> ElastiCache (Valkey, Redis-compatible), TLS on
#   cart     -> DynamoDB

resource "aws_security_group" "data" {
  name        = "${var.project}-data"
  description = "Databases and cache: reachable only from the private (EKS) subnets"
  vpc_id      = module.vpc.vpc_id
}

resource "aws_vpc_security_group_ingress_rule" "data" {
  for_each = {
    for pair in setproduct([3306, 5432, 6379], local.private_subnets) :
    "${pair[0]}-${pair[1]}" => { port = pair[0], cidr = pair[1] }
  }

  security_group_id = aws_security_group.data.id
  ip_protocol       = "tcp"
  from_port         = each.value.port
  to_port           = each.value.port
  cidr_ipv4         = each.value.cidr
  description       = "from private subnet ${each.value.cidr}"
}

########################################
# RDS
########################################

resource "aws_db_subnet_group" "main" {
  name       = var.project
  subnet_ids = module.vpc.private_subnets
}

# Letters and digits only: the Go MySQL driver and JDBC URLs get these values
# unescaped, so special characters would only cause trouble.
resource "random_password" "catalog_db" {
  length  = 32
  special = false
}

resource "random_password" "orders_db" {
  length  = 32
  special = false
}

resource "aws_db_instance" "catalog" {
  identifier     = "${var.project}-catalog"
  engine         = "mysql"
  engine_version = "8.4"
  instance_class = "db.t4g.micro"

  allocated_storage = 20
  storage_type      = "gp3"
  storage_encrypted = true

  db_name  = "catalog"
  username = "catalog"
  password = random_password.catalog_db.result

  db_subnet_group_name   = aws_db_subnet_group.main.name
  vpc_security_group_ids = [aws_security_group.data.id]
  publicly_accessible    = false
  multi_az               = false

  backup_retention_period = 1
  skip_final_snapshot     = true # demo environment: destroy must be fast and free
  deletion_protection     = false
  apply_immediately       = true
}

resource "aws_db_instance" "orders" {
  identifier     = "${var.project}-orders"
  engine         = "postgres"
  engine_version = "16"
  instance_class = "db.t4g.micro"

  allocated_storage = 20
  storage_type      = "gp3"
  storage_encrypted = true

  db_name  = "orders"
  username = "orders"
  password = random_password.orders_db.result

  db_subnet_group_name   = aws_db_subnet_group.main.name
  vpc_security_group_ids = [aws_security_group.data.id]
  publicly_accessible    = false
  multi_az               = false

  backup_retention_period = 1
  skip_final_snapshot     = true
  deletion_protection     = false
  apply_immediately       = true
}

########################################
# ElastiCache (Valkey) for checkout
########################################

resource "aws_elasticache_subnet_group" "main" {
  name       = var.project
  subnet_ids = module.vpc.private_subnets
}

resource "aws_elasticache_replication_group" "checkout" {
  replication_group_id = "${var.project}-checkout"
  description          = "Checkout session storage"

  engine               = "valkey"
  engine_version       = "8.0"
  parameter_group_name = "default.valkey8"
  node_type            = "cache.t4g.micro"
  num_cache_clusters   = 1
  port                 = 6379

  subnet_group_name  = aws_elasticache_subnet_group.main.name
  security_group_ids = [aws_security_group.data.id]

  at_rest_encryption_enabled = true
  transit_encryption_enabled = true
  automatic_failover_enabled = false
  apply_immediately          = true
}

########################################
# DynamoDB for cart (schema expected by the cart service)
########################################

resource "aws_dynamodb_table" "carts" {
  name         = "${var.project}-carts"
  billing_mode = "PAY_PER_REQUEST"
  hash_key     = "id"

  attribute {
    name = "id"
    type = "S"
  }

  attribute {
    name = "customerId"
    type = "S"
  }

  global_secondary_index {
    name            = "idx_global_customerId"
    hash_key        = "customerId"
    projection_type = "ALL"
  }
}

########################################
# SQS for order events (replaces RabbitMQ / Amazon MQ)
########################################

resource "aws_sqs_queue" "orders_events" {
  name                      = "${var.project}-orders-events"
  sqs_managed_sse_enabled   = true
  message_retention_seconds = 86400
}
