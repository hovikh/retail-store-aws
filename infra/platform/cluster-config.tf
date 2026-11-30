# Cluster-wide Kubernetes objects that the application deploy pipeline is not
# allowed to create (its access is limited to the app namespace):
#   - the app namespace
#   - IngressClass "alb" for the Auto Mode load balancer controller
#   - the database credential Secrets read by catalog and orders
# They are packaged as a tiny local Helm chart: unlike kubernetes_manifest,
# Helm does not need the cluster's CRDs to exist at plan time, so a single
# apply can create the cluster and these objects.

resource "helm_release" "cluster_config" {
  name      = "cluster-config"
  namespace = "kube-system"
  chart     = "${path.module}/charts/cluster-config"

  values = [yamlencode({
    namespace = var.app_namespace
    catalogDb = {
      username = aws_db_instance.catalog.username
      password = random_password.catalog_db.result
    }
    ordersDb = {
      username = aws_db_instance.orders.username
      password = random_password.orders_db.result
    }
  })]

  depends_on = [module.eks]
}
