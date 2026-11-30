#!/usr/bin/env bash
# Deploys the whole application (umbrella chart src/app/chart) to EKS.
# Used by .github/workflows/deploy.yml and can be run by hand:
#   deploy/deploy.sh [image-tag]
# Without a tag it uses the last commit that changed a service, i.e. the last
# commit the build pipeline produced images for.
set -euo pipefail

PROJECT=retail-hovik
REGION="${AWS_REGION:-eu-central-1}"
ROOT="$(git rev-parse --show-toplevel)"
cd "$ROOT"

TAG="${1:-}"
if [ -z "$TAG" ]; then
  TAG="$(git log -1 --format=%H -- src/ui src/catalog src/cart src/checkout src/orders .github/workflows/build.yml)"
fi
echo "image tag: $TAG"

# Non-secret settings published by Terraform
SETTINGS="$(aws ssm get-parameter --region "$REGION" --name "/$PROJECT/app-settings" --query Parameter.Value --output text)"
setting() { python3 -c 'import json,sys; print(json.loads(sys.argv[1])[sys.argv[2]])' "$SETTINGS" "$1"; }
NAMESPACE="$(setting namespace)"

ACCOUNT="$(aws sts get-caller-identity --query Account --output text)"
REGISTRY="$ACCOUNT.dkr.ecr.$REGION.amazonaws.com"

aws eks update-kubeconfig --region "$REGION" --name "$PROJECT" >/dev/null

images=()
for svc in ui catalog cart checkout orders; do
  images+=(--set-string "$svc.image.repository=$REGISTRY/$PROJECT/$svc")
  images+=(--set-string "$svc.image.tag=$TAG")
done

helm dependency update src/app/chart >/dev/null

helm upgrade --install retail src/app/chart \
  --namespace "$NAMESPACE" \
  -f deploy/values/aws.yaml \
  "${images[@]}" \
  --set-string "catalog.app.persistence.endpoint=$(setting catalogDb)" \
  --set-string "orders.app.persistence.endpoint=$(setting ordersDb)" \
  --set-string "orders.app.messaging.sqs.topic=$(setting ordersQueue)" \
  --set-string "orders.app.aws.region=$REGION" \
  --set-string "cart.app.persistence.dynamodb.tableName=$(setting cartsTable)" \
  --set-string "cart.app.aws.region=$REGION" \
  --set-string "checkout.app.persistence.redis.endpoint=$(setting checkoutRedis)" \
  --wait --timeout 15m

kubectl get pods,ingress -n "$NAMESPACE"
echo
echo "store URL: http://$(kubectl get ingress -n "$NAMESPACE" -o jsonpath='{.items[0].status.loadBalancer.ingress[0].hostname}')"
