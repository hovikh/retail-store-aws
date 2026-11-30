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

# Non-secret settings published by Terraform:
#   /retail-hovik/app-settings  platform stack: endpoints, table and queue names
#   /retail-hovik/domain        bootstrap stack: domain, Route53 zone, ACM certificate
param() { aws ssm get-parameter --region "$REGION" --name "/$PROJECT/$1" --query Parameter.Value --output text; }
jget() { python3 -c 'import json,sys; print(json.loads(sys.argv[1])[sys.argv[2]])' "$1" "$2"; }
SETTINGS="$(param app-settings)"
DOMAIN_SETTINGS="$(param domain)"
setting() { jget "$SETTINGS" "$1"; }

NAMESPACE="$(setting namespace)"
DOMAIN="$(jget "$DOMAIN_SETTINGS" domain)"
ZONE_ID="$(jget "$DOMAIN_SETTINGS" hostedZoneId)"
CERT_ARN="$(jget "$DOMAIN_SETTINGS" certificateArn)"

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
  --set-string "ui.ingress.hosts[0]=$DOMAIN" \
  --set-string "ui.ingress.annotations.alb\.ingress\.kubernetes\.io/certificate-arn=$CERT_ARN" \
  --wait --timeout 15m

kubectl get pods,ingress -n "$NAMESPACE"

# helm --wait does not wait for the ALB, so wait for its host name here
ALB_HOST=""
for _ in $(seq 1 60); do
  ALB_HOST="$(kubectl get ingress -n "$NAMESPACE" -o jsonpath='{.items[0].status.loadBalancer.ingress[0].hostname}')"
  [ -n "$ALB_HOST" ] && break
  sleep 10
done
[ -n "$ALB_HOST" ] || { echo "ingress has no load balancer after 10 minutes" >&2; exit 1; }

# Point the domain at the ALB (alias record: free, follows the ALB's IPs)
ALB_ZONE="$(aws elbv2 describe-load-balancers --region "$REGION" \
  --query "LoadBalancers[?DNSName=='$ALB_HOST'].CanonicalHostedZoneId | [0]" --output text)"
CHANGE="$(printf '{"Comment":"set by deploy.sh","Changes":[{"Action":"UPSERT","ResourceRecordSet":{"Name":"%s","Type":"A","AliasTarget":{"HostedZoneId":"%s","DNSName":"%s","EvaluateTargetHealth":false}}}]}' \
  "$DOMAIN" "$ALB_ZONE" "$ALB_HOST")"
aws route53 change-resource-record-sets --hosted-zone-id "$ZONE_ID" --change-batch "$CHANGE" >/dev/null

echo
echo "load balancer: $ALB_HOST"
echo "store URL: https://$DOMAIN"
