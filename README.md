# Retail Store on AWS

[![build](https://github.com/hovikh/retail-store-aws/actions/workflows/build.yml/badge.svg?branch=main)](https://github.com/hovikh/retail-store-aws/actions/workflows/build.yml)
[![infra](https://github.com/hovikh/retail-store-aws/actions/workflows/infra.yml/badge.svg?branch=main)](https://github.com/hovikh/retail-store-aws/actions/workflows/infra.yml)
[![deploy](https://github.com/hovikh/retail-store-aws/actions/workflows/deploy.yml/badge.svg?branch=main)](https://github.com/hovikh/retail-store-aws/actions/workflows/deploy.yml)

Final project of the ACA DevOps course: the
[AWS Containers Retail Sample](https://github.com/aws-containers/retail-store-sample-app)
deployed to AWS with our own infrastructure as code and CI/CD pipelines.

**Store: https://retail.wandai.am**

- **Orchestrator:** Amazon EKS 1.34 in Auto Mode
- **Data:** RDS MySQL (catalog), RDS PostgreSQL (orders), ElastiCache Valkey
  (checkout), DynamoDB (carts), SQS (order events)
- **Edge:** Application Load Balancer, ACM certificate, Route53
- **IaC:** Terraform (two stacks: `infra/bootstrap`, `infra/platform`)
- **CI/CD:** GitHub Actions with OIDC (no AWS keys stored), images in Amazon ECR
- **Security:** one IAM role per pipeline job, EKS Pod Identity per service,
  EKS access entries, private data services

See **[docs/ARCHITECTURE.md](docs/ARCHITECTURE.md)** for the design, the IAM
model and the reasons behind each choice.

## Screenshots

Screenshots of the running store are in [`docs/images/deployed/`](docs/images/deployed/).

## Repository layout

```
src/<service>/        application code + Dockerfiles (ui, catalog, cart, checkout, orders)
src/app/chart/        umbrella Helm chart
infra/bootstrap/      state bucket, ECR, GitHub OIDC roles, Route53 zone, ACM (applied once by hand)
infra/platform/       VPC, EKS, RDS, ElastiCache, DynamoDB, SQS, Pod Identity (applied by CI)
deploy/               deploy.sh + Helm values for AWS
.github/workflows/    build, infra, deploy
docs/                 architecture, screenshots
```

## Pipelines

| Workflow | Trigger | What it does |
|---|---|---|
| `build` | change in `src/<service>/` | builds the 5 images from their Dockerfiles; on `main` pushes them to ECR tagged with the commit SHA |
| `infra` | change in `infra/platform/`, or manual | PR: `terraform plan` (read-only role). `main`: plan + apply. Manual: `apply` or `destroy` |
| `deploy` | successful `build` on `main`, change in `deploy/` or the chart, or manual | `helm upgrade` of the whole app into EKS, points the domain at the ALB |

## Setting it up from scratch

Requirements: AWS CLI, Terraform >= 1.10, kubectl, Helm, GitHub CLI, an AWS
user with administrator rights, and a Route53 hosted zone for the domain.

1. **Bootstrap** (once, as administrator):
   ```bash
   cd infra/bootstrap
   terraform init -backend=false && terraform apply   # first run: local state
   terraform init -migrate-state                      # then move state into the new S3 bucket
   ```
2. **GitHub repository variables** from the bootstrap outputs:
   `AWS_REGION`, `ECR_REGISTRY`, `AWS_ROLE_ECR_PUSH`, `AWS_ROLE_TF_PLAN`,
   `AWS_ROLE_TF_APPLY`, `AWS_ROLE_DEPLOY`, and `PLATFORM_ENABLED=true`.
3. **Platform:** run the `infra` workflow (or `terraform apply` in `infra/platform`).
4. **Images:** run the `build` workflow.
5. **Application:** `deploy` runs automatically after `build`
   (or by hand: `deploy/deploy.sh [commit-sha]`).

## Stopping it (save money)

```bash
gh variable set PLATFORM_ENABLED --body false -R hovikh/retail-store-aws
gh workflow run infra.yml -f action=destroy -R hovikh/retail-store-aws
```

Bootstrap (images, state, DNS zone, certificate) stays, so bringing the
platform back is: `PLATFORM_ENABLED=true`, run `infra` with `apply`, run `deploy`.

## Application

The application is unchanged upstream code apart from a few fixes listed in
[ARCHITECTURE.md, section 8](docs/ARCHITECTURE.md#8-changes-to-the-upstream-application).

| Service | Language | Description |
|---|---|---|
| [ui](src/ui/) | Java | store front end |
| [catalog](src/catalog/) | Go | product catalog API |
| [cart](src/cart/) | Java | shopping cart API |
| [checkout](src/checkout/) | Node.js | orchestrates the checkout |
| [orders](src/orders/) | Java | orders API |

## License

The application code is from
[aws-containers/retail-store-sample-app](https://github.com/aws-containers/retail-store-sample-app)
and is licensed under MIT-0 (see [LICENSE](LICENSE)). This project is for
educational purposes only.
