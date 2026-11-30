# Architecture and decisions

This document explains how the retail store runs on AWS, why it is built this
way, and where each piece lives in the repository. The application code comes
from [aws-containers/retail-store-sample-app](https://github.com/aws-containers/retail-store-sample-app);
everything else (infrastructure, pipelines, deployment) is our own.

- Store: **https://retail.wandai.am**
- AWS account `452183714679`, region `eu-central-1` (Frankfurt)

## 1. Overview

```mermaid
flowchart LR
  user((Customer)) -->|HTTPS 443<br>HTTP 80 -> 301| alb[ALB<br>ACM certificate]
  r53[Route53<br>retail.wandai.am] -.alias A.-> alb

  subgraph vpc[VPC 10.20.0.0/16, 2 AZs]
    subgraph eks[EKS 1.34 Auto Mode, namespace retail]
      ui[ui<br>Java]
      catalog[catalog<br>Go]
      carts[carts<br>Java]
      checkout[checkout<br>Node]
      orders[orders<br>Java]
    end
    mysql[(RDS MySQL 8.4)]
    pg[(RDS PostgreSQL 16)]
    valkey[(ElastiCache Valkey 8<br>TLS)]
  end

  alb --> ui
  ui --> catalog & carts & checkout & orders
  checkout --> orders
  catalog --> mysql
  orders --> pg
  checkout --> valkey
  carts -->|Pod Identity| ddb[(DynamoDB<br>retail-hovik-carts)]
  orders -->|Pod Identity| sqs[[SQS<br>orders-events]]
```

| Component | Language | Backend on AWS | How it connects |
|---|---|---|---|
| ui | Java (Spring) | none | calls the other services over cluster DNS |
| catalog | Go | RDS MySQL 8.4 | user/password from Secret `catalog-db` |
| carts | Java | DynamoDB `retail-hovik-carts` | IAM role via EKS Pod Identity, no keys |
| checkout | Node.js | ElastiCache Valkey 8 (Redis compatible) | TLS (in-transit encryption on) |
| orders | Java | RDS PostgreSQL 16 + SQS `retail-hovik-orders-events` | Secret `orders-db`; SQS via Pod Identity |

A full order goes through every backend: the cart is stored in DynamoDB,
checkout keeps the session in Valkey, orders saves the order in PostgreSQL and
publishes an "order created" event to SQS.

## 2. Repository layout

| Path | What it is |
|---|---|
| `src/<service>/` | Application code and Dockerfiles (upstream, small fixes listed in section 8) |
| `src/app/chart/` | Umbrella Helm chart that installs all five services |
| `infra/bootstrap/` | Terraform, long-lived: state bucket, ECR, GitHub OIDC + CI roles, Route53 zone, ACM certificate |
| `infra/platform/` | Terraform, can be destroyed when idle: VPC, EKS, RDS, ElastiCache, DynamoDB, SQS, Pod Identity, in-cluster config |
| `deploy/` | `deploy.sh` and Helm values for AWS (`values/aws.yaml`) |
| `.github/workflows/` | `build.yml`, `infra.yml`, `deploy.yml` |
| `docs/` | This document and screenshots of the running store |

Upstream IaC and automation were removed: `terraform/`, the upstream
`.github/` workflows, release-please, renovate, mergify and `oss/`.

## 3. Infrastructure (Terraform)

### Two stacks

The infrastructure is split by lifetime:

- **bootstrap** is created once, by hand, by an administrator
  (`terraform apply` in `infra/bootstrap`). It holds what must survive a
  platform rebuild: the Terraform state bucket, ECR repositories (images),
  the IAM roles that CI uses, the Route53 zone (its NS records are delegated
  from the parent domain and must not change) and the TLS certificate.
  It is not run from CI on purpose: CI would need permission to change its
  own roles.
- **platform** is everything that costs money per hour. It is applied and
  destroyed by the `infra` pipeline.

State is in S3 bucket `retail-hovik-tfstate-452183714679` (versioned,
encrypted, public access blocked, TLS-only bucket policy). Locking uses S3
native lock files (`use_lockfile`), so no DynamoDB lock table is needed.
Provider versions are pinned by the committed `.terraform.lock.hcl`.

### Network

- VPC `10.20.0.0/16` in two availability zones (`terraform-aws-modules/vpc`).
- Private subnets (`/20`) for EKS nodes, pods, RDS and ElastiCache; public
  subnets (`/24`) only for the ALB and the NAT gateway.
- One NAT gateway instead of one per AZ: a deliberate cost saving for a study
  project. In production there would be one per AZ.
- Subnets are tagged `kubernetes.io/role/elb` / `internal-elb` so the load
  balancer controller knows where to place ALBs.

### EKS

- EKS 1.34 in **Auto Mode** (`terraform-aws-modules/eks` v21). AWS manages
  the nodes (Karpenter-based node pools `general-purpose` and `system`),
  the VPC CNI, CoreDNS, kube-proxy, EBS CSI and the AWS Load Balancer
  Controller. We do not run node groups or install controllers ourselves.
- Access is controlled with **EKS access entries**, not the `aws-auth` ConfigMap:

  | Principal | Access policy | Scope |
  |---|---|---|
  | `hovik-admin` (human) | AmazonEKSClusterAdminPolicy | cluster |
  | `gha-retail-hovik-tf-apply` | AmazonEKSClusterAdminPolicy | cluster |
  | `gha-retail-hovik-tf-plan` | AmazonEKSAdminViewPolicy | cluster (read-only) |
  | `gha-retail-hovik-deploy` | AmazonEKSEditPolicy | namespace `retail` only |

- The API endpoint is public so GitHub-hosted runners can reach it; every
  call still needs IAM authentication and an access entry.
- Control-plane logging and KMS secret encryption are off to stay within the
  free-plan budget (Kubernetes Secrets are still encrypted at rest by EKS
  with AWS-owned keys).

### Data services

| Need | Upstream default | Our choice | Why |
|---|---|---|---|
| catalog DB | MySQL container | RDS MySQL 8.4, db.t4g.micro | managed backups, patching |
| orders DB | PostgreSQL container | RDS PostgreSQL 16, db.t4g.micro | same |
| checkout store | Redis container | ElastiCache Valkey 8, cache.t4g.micro, TLS | managed, Redis-compatible, cheaper than Redis OSS engine |
| carts store | DynamoDB (supported) | DynamoDB on-demand + GSI `idx_global_customerId` | serverless, pay per request |
| orders events | RabbitMQ | **SQS** | the orders service already supports SQS; serverless, no broker to run (Amazon MQ would cost ~$0.05/h even idle) |
| catalog search | OpenSearch (optional) | not used | optional feature, OpenSearch is expensive |

All data services are in private subnets. One security group
`retail-hovik-data` allows only ports 3306/5432/6379 and only from the private
subnet CIDRs. RDS and ElastiCache are encrypted at rest; ElastiCache also in
transit. Database passwords are generated by Terraform (`random_password`) and
written straight into Kubernetes Secrets (see below); they never appear in
pipelines or Helm values.

Study-project shortcuts (would be different in production): one RDS instance
without Multi-AZ, backup retention 1 day, `skip_final_snapshot`, no deletion
protection, one ElastiCache node.

### Things inside the cluster created by Terraform

`infra/platform/charts/cluster-config` is a small local Helm chart that
Terraform installs (helm provider). It creates:

- namespace `retail`;
- `IngressClassParams` + `IngressClass alb` (controller `eks.amazonaws.com/alb`,
  scheme internet-facing): Auto Mode ships the controller but not the class;
- Secrets `catalog-db` and `orders-db` with the generated DB credentials.

### Settings hand-off: Terraform -> deploy

The deploy pipeline never reads Terraform state (state contains passwords).
Terraform publishes only non-secret values to SSM Parameter Store:

- `/retail-hovik/app-settings` (platform): DB endpoints, Valkey endpoint,
  DynamoDB table, SQS queue, namespace;
- `/retail-hovik/domain` (bootstrap): domain, Route53 zone id, ACM certificate ARN.

`deploy/deploy.sh` reads these two parameters and passes them to Helm.

## 4. Security and IAM (least privilege)

### No long-lived keys

GitHub Actions logs in to AWS with **OIDC**: each job receives a short-lived
token from GitHub and exchanges it for temporary credentials of one IAM role.
No AWS access keys are stored in GitHub. Role ARNs are repository
*variables* (an ARN is not a secret).

The trust policies match the immutable numeric IDs GitHub puts into the token
(`repo:hovikh@163982275/retail-store-aws@1477522890:ref:refs/heads/main`).
If the repository were deleted and someone created a new one with the same
name, its workflows still could not assume our roles.

### One role per job

| Role | Who can assume | Permissions |
|---|---|---|
| `gha-retail-hovik-ecr-push` | `main` only | `ecr:GetAuthorizationToken` + push/pull on the 5 project repositories only |
| `gha-retail-hovik-tf-plan` | any branch / PR | `ReadOnlyAccess` + write only `*.tflock` objects in the state bucket |
| `gha-retail-hovik-tf-apply` | `main` only | `PowerUserAccess` (no IAM) + IAM only on `retail-hovik-*` roles/policies, EKS OIDC provider, service-linked roles |
| `gha-retail-hovik-deploy` | `main` only | `eks:DescribeCluster` on our cluster, `ssm:GetParameter` on `/retail-hovik/*`, find the ALB, UPSERT one A record (see below) |

Notes:

- Pull requests can only plan. Anything that changes AWS runs on `main`.
- CI roles are named `gha-retail-hovik-*` while the apply role may manage
  only `retail-hovik-*` IAM objects, so the pipeline **cannot edit its own
  permissions** or create a more powerful role for itself.
- The deploy role may change exactly one DNS record. The policy uses the
  conditions `route53:ChangeResourceRecordSetsNormalizedRecordNames =
  retail.wandai.am`, `...RecordTypes = A`, `...Actions = UPSERT` on our zone
  only.
- Inside Kubernetes the deploy role can edit only the `retail` namespace
  (access entry with namespace scope): it cannot touch `kube-system`, nodes
  or cluster-wide objects.

### Pods: EKS Pod Identity

Only two services call AWS APIs, and each has its own role:

| Service account | Role | Allowed |
|---|---|---|
| `retail/carts` | `retail-hovik-carts` | item read/write + `DescribeTable` on table `retail-hovik-carts` and its indexes |
| `retail/orders` | `retail-hovik-orders` | `SendMessage`, `GetQueueUrl`, `GetQueueAttributes` on queue `retail-hovik-orders-events` |

Pod Identity was chosen over IRSA: no OIDC provider per cluster and no
annotations on service accounts; the association (namespace + service
account -> role) is a Terraform resource. Other pods get no AWS credentials
at all.

### Other measures

- ECR: immutable tags, scan on push, lifecycle policy (keep 15 images).
- Images are tagged with the git commit SHA, never `latest`, so every running
  pod can be traced to a commit, and a rollback is "deploy an older SHA".
- TLS terminates at the ALB with an ACM certificate (DNS-validated, renewed
  automatically); HTTP is redirected to HTTPS; TLS policy
  `ELBSecurityPolicy-TLS13-1-2-2021-06` (TLS 1.2/1.3 only).
- Databases and cache are not reachable from the internet.

## 5. CI/CD pipelines

```mermaid
flowchart LR
  push[push to main] --> build
  push -->|infra/platform changed| infra
  push -->|deploy/ or chart changed| deploy
  build[build<br>5 images in parallel -> ECR] -->|workflow_run success| deploy[deploy<br>helm upgrade]
  infra[infra<br>terraform fmt, validate, plan, apply]
  pr[pull request] -->|plan only, read-only role| infra
  pr -->|build without push| build
```

### build (`.github/workflows/build.yml`)

- Runs when code under `src/<service>/` changes.
- Matrix of the five services, built in parallel with Docker Buildx from the
  **existing upstream Dockerfiles**, `linux/amd64`. All five always get the
  same tag, so one commit SHA describes one complete version of the app;
  unchanged services rebuild from cache in seconds.
- Pull requests build without AWS access (no role is assumed).
- Pushes `<registry>/retail-hovik/<service>:<git sha>` only on `main`;
  on pull requests it only builds (proves the Dockerfile works).
- If the tag already exists in ECR the build is skipped (tags are immutable).
- Layer cache in GitHub Actions cache, one scope per service.

### infra (`.github/workflows/infra.yml`)

- Pull request: `fmt -check`, `validate`, `plan` with the read-only role.
- Push to `main`: the same, then `apply` with the apply role.
- Manual run with `destroy`: uninstalls the application first (the ALB is
  created by Kubernetes, not Terraform, and would block VPC deletion), waits
  until the load balancer is gone, removes the DNS record, then
  `terraform destroy`.
- Cost switch: repository variable `PLATFORM_ENABLED`. If it is not `true`,
  apply and deploy are skipped, so a push cannot recreate a destroyed platform.
- `concurrency` makes sure two Terraform runs never touch the same state.

### deploy (`.github/workflows/deploy.yml`)

- Runs after every successful `build` on `main` (via `workflow_run`), on
  changes to `deploy/` or the umbrella chart, or by hand with an optional tag.
- Runs `deploy/deploy.sh`:
  1. image tag = last commit that changed a service (= last commit that has images);
  2. reads settings from SSM;
  3. `helm upgrade --install retail src/app/chart -f deploy/values/aws.yaml`
     with images, endpoints, queue/table names, host and certificate,
     `--wait` (fails the job if pods do not become ready);
  4. waits for the ALB and UPSERTs the alias record `retail.wandai.am -> ALB`.
- Rollback: run the workflow by hand with an older commit SHA as `tag`.

A push that changes both code and deploy config is deployed once: the
push-triggered deploy sees that the commit changes a service, skips itself,
and leaves the deploy to the build's `workflow_run` (by then the images exist).

## 6. DNS and HTTPS

- `retail.wandai.am` is a Route53 hosted zone. The parent domain `wandai.am`
  is hosted at the registrar (name.am), which delegates the subdomain with
  four NS records to Route53.
- The zone was created once by hand and imported into the bootstrap stack,
  so the NS values given to the registrar never change; `prevent_destroy`
  protects it.
- The ACM certificate is validated with a DNS record in the same zone.
- The ALB is created by Kubernetes (Ingress), so Terraform does not know its
  name. `deploy.sh` creates the alias A record after each deploy. An alias
  record is free and follows the ALB if its IPs change. (ExternalDNS would do
  the same, but would be one more controller with its own IAM role for a
  single record.)

## 7. Cost control

The account is on the AWS free plan with limited credits, so the platform is
not left running when nobody uses it:

```bash
gh variable set PLATFORM_ENABLED --body false -R hovikh/retail-store-aws
gh workflow run infra.yml -f action=destroy -R hovikh/retail-store-aws
```

To bring it back: set `PLATFORM_ENABLED` to `true`, run `infra` with `apply`,
then run `deploy`. Images, state, DNS zone and certificate stay in bootstrap,
so nothing has to be rebuilt.

Main hourly costs while running: EKS control plane, Auto Mode nodes, NAT
gateway, ALB, two RDS micro instances, one ElastiCache micro node. DynamoDB,
SQS, ECR, Route53 and ACM cost almost nothing at this traffic.

## 8. Changes to the upstream application

Bugs found while wiring the app to AWS, fixed in our copy:

1. **checkout used a mock orders service.** The upstream umbrella values set
   `checkout.retail.checkout.endpoints.orders`, but the checkout chart reads
   `app.endpoints.orders`. Without the right key checkout silently falls back
   to `MockOrdersService` and orders never reach the orders service. Fixed in
   `deploy/values/aws.yaml`.
2. **orders chart had no SQS option** although the code supports it
   (`SqsMessagingConfig`). Added `RETAIL_ORDERS_MESSAGING_SQS_TOPIC` to
   `src/orders/chart/templates/configmap.yml`.
3. **carts and orders need `AWS_REGION`.** Their AWS SDK clients use the
   default region chain, which has nothing to read inside a pod. Added an
   optional `AWS_REGION` to both charts' ConfigMaps.
4. **checkout Dockerfile** pulled `node` from Docker Hub; changed to the same
   image from the ECR Public mirror (`public.ecr.aws/docker/library/node`)
   to avoid Docker Hub rate limits in CI.
5. Documentation typo: the orders README names
   `RETAIL_CHECKOUT_PERSISTENCE_PROVIDER`, the real variable is
   `RETAIL_ORDERS_PERSISTENCE_PROVIDER`.

## 9. Known limitations / next steps

- Single NAT gateway, single-AZ RDS and ElastiCache (cost).
- No Horizontal Pod Autoscaler or PodDisruptionBudgets yet.
- No CloudWatch Container Insights / alarms yet (cost).
- Some GitHub actions still target Node.js 20 (deprecation warning only).
- The `recommendations` service in upstream has only an API spec, no code,
  so it is not deployed.
