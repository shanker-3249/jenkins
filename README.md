# Cloud Deploy Demo

A production-ready Node.js application deployed to AWS EC2 using Terraform for infrastructure-as-code and GitHub Actions for CI/CD. Built as a reference implementation of a minimal, cost-aware cloud deployment.

---

## Architecture

```
┌─────────────────────────────────────────────────────────────────────────┐
│  Developer / GitHub                                                      │
│                                                                          │
│  git push ──► GitHub Actions CI/CD                                       │
│                  │                                                        │
│         ┌────────┴─────────┐                                             │
│      Test (Jest)    Terraform apply ──► S3 state bucket                  │
│         └────────┬─────────┘           DynamoDB lock                    │
│               Deploy App                                                  │
│            (SSM RunCommand) ──────────────────────────┐                  │
│               Smoke test ◄─── GET /health ────────────┤                  │
└──────────────────────────────────────────────────────-│─────────────────┘
                                                         │
┌────────────────────────────────────────────────────────▼────────────────┐
│  AWS Cloud (us-east-1)                                                   │
│                                                                          │
│  IAM Role ──► EC2 Instance (t4g.micro, Amazon Linux 2023)               │
│  Security Group    ├── nginx :80 (reverse proxy)                         │
│                    ├── Node.js :3000 (Express app)                       │
│                    └── PM2 (process manager)                             │
│                         │                                                 │
│  Elastic IP ◄───────────┘                                                │
│  CloudWatch  ◄──── metrics / logs / CPU alarm                            │
│  SSM Session Manager  (zero-SSH shell access)                            │
│  S3 Bucket  (Terraform state + deploy bundles)                           │
│  DynamoDB   (state lock)                                                 │
└─────────────────────────────────────────────────────────────────────────┘
         │
         ▼  HTTP :80
    Internet Users
```

See [`architecture.svg`](./architecture.svg) for the full visual diagram.

---

## Repository Structure

```
cloud-deploy-demo/
├── app/
│   ├── server.js              # Express application
│   ├── package.json
│   ├── public/
│   │   └── index.html         # Frontend dashboard
│   └── __tests__/
│       └── server.test.js     # Jest test suite
├── terraform/
│   ├── main.tf                # All AWS resources
│   ├── variables.tf           # Input variables
│   ├── outputs.tf             # Exported values
│   ├── user_data.sh.tpl       # EC2 bootstrap script
│   └── terraform.tfvars.example
├── .github/
│   └── workflows/
│       └── deploy.yml         # CI/CD pipeline
├── scripts/
│   ├── bootstrap-state.sh     # One-time S3/DynamoDB setup
│   └── setup-oidc.sh          # GitHub OIDC trust setup
├── architecture.svg
└── README.md
```

---

## Prerequisites

| Tool | Version | Purpose |
|------|---------|---------|
| [Terraform](https://developer.hashicorp.com/terraform/install) | ≥ 1.6 | Infrastructure provisioning |
| [Node.js](https://nodejs.org) | ≥ 18 | Application runtime |
| [AWS CLI](https://aws.amazon.com/cli/) | v2 | AWS interaction |
| AWS account | — | Cloud provider |
| GitHub repository | — | Source control + CI/CD |

---

## Quick Start

### 1. Bootstrap (one-time)

```bash
# Create the S3 bucket and DynamoDB table for Terraform state
export AWS_REGION=us-east-1
bash scripts/bootstrap-state.sh

# Create the GitHub Actions IAM role (keyless OIDC auth)
# Edit GITHUB_ORG and GITHUB_REPO in the script first
bash scripts/setup-oidc.sh
```

### 2. Configure GitHub Secrets

Add these secrets to your GitHub repository (`Settings → Secrets → Actions`):

| Secret | Value | Description |
|--------|-------|-------------|
| `AWS_ROLE_ARN` | `arn:aws:iam::ACCOUNT:role/...` | Output of `setup-oidc.sh` |
| `TF_STATE_BUCKET` | `cloud-deploy-demo-tfstate` | S3 bucket name |
| `DEPLOY_BUCKET` | `cloud-deploy-demo-tfstate` | Can reuse state bucket |

### 3. Configure Terraform

```bash
cd terraform
cp terraform.tfvars.example terraform.tfvars
# Edit terraform.tfvars — at minimum, set ssh_allowed_cidrs to your IP
```

### 4. Deploy

```bash
# Push to main — CI/CD handles the rest
git push origin main
```

The pipeline will:
1. Run Jest tests
2. Run `terraform apply` (provisions / updates AWS infrastructure)
3. Bundle and deploy the app to EC2 via SSM
4. Run a smoke test against `/health`

### 5. Access the application

```bash
cd terraform && terraform output public_url
# → http://1.2.3.4
```

---

## Local Development

```bash
cd app
npm install
npm run dev     # starts nodemon on :3000
npm test        # runs Jest with coverage
```

---

## CI/CD Pipeline

The workflow (`.github/workflows/deploy.yml`) has four jobs:

```
on: push to main  ─────────────────────────────────────────────────────►
                   test  →  terraform-apply  →  deploy-app  →  smoke-test
on: pull_request  ─►
                   test  →  terraform-plan  (plan posted as PR comment)
```

**Job: test** — installs dependencies, runs Jest, uploads coverage artifact.

**Job: terraform-plan** (PRs only) — `terraform init/validate/plan`, posts the plan as a PR comment so reviewers can see infra changes.

**Job: terraform-apply** (main only) — applies the Terraform plan with the current commit SHA as `app_version`. Outputs the public IP.

**Job: deploy-app** — packages `app/` as a tarball, uploads to S3, issues an SSM RunCommand to extract and restart PM2 on the instance, then polls `/health` until it returns 200.

**Keyless authentication** — GitHub Actions assumes an IAM role via OIDC (`aws-actions/configure-aws-credentials`). No long-lived credentials are stored anywhere.

---

## Infrastructure Details

### EC2 Instance

- **AMI**: Latest Amazon Linux 2023 (arm64) — fetched dynamically by Terraform
- **Type**: `t4g.micro` (2 vCPU, 1 GB RAM, arm64 Graviton2)
- **Disk**: 20 GB gp3, encrypted at rest
- **Access**: SSM Session Manager (no SSH keys required in production)

### IAM Role & Policies

The instance profile attaches three policies:

| Policy | Type | Purpose |
|--------|------|---------|
| `AmazonSSMManagedInstanceCore` | AWS managed | SSM Session Manager access |
| `CloudWatchAgentServerPolicy` | AWS managed | Ship logs and metrics |
| `cloud-deploy-demo-s3-policy` | Custom inline | Read-only access to app assets bucket |

The GitHub Actions role uses a custom trust policy scoped to the specific repo and branch — it cannot be assumed by any other GitHub workflow.

### Networking

- **Security group**: Inbound port 80 (HTTP), 3000 (app), 22 (SSH — restrict or remove in production); all outbound
- **Elastic IP**: Prevents the public IP changing when the instance is replaced
- **No VPC customisation**: Uses the default VPC to minimise setup overhead; a custom VPC is the right choice for production

### Application Stack

| Component | Role |
|-----------|------|
| Express 4 | HTTP server |
| nginx | Reverse proxy, port 80 → 3000, handles keep-alive |
| PM2 | Process manager; auto-restarts on crash, persists across reboots |
| CloudWatch Agent | Ships app logs to CloudWatch Logs; memory/disk metrics |

---

## Design Decisions

### Why AWS?

AWS was chosen for its breadth of managed services, the Free Tier (t4g.micro is covered for 12 months), and the widest ecosystem of tooling. The architecture deliberately avoids AWS-specific locking in the application layer — the Node.js app is portable to any cloud with no changes.

### Why Terraform instead of CDK or CloudFormation?

Terraform is cloud-agnostic and uses a declarative syntax that reads closely to the architecture diagram. The S3 + DynamoDB backend provides collaborative state management out of the box. CDK would be preferable in an organisation already invested in TypeScript; CloudFormation would be preferable if avoiding a third-party tool matters.

### Why a VM instead of ECS or Lambda?

A VM is the simplest unit that satisfies "public HTTP access + IAM role". It avoids the orchestration complexity of ECS and the cold-start constraints of Lambda while remaining easy to reason about and debug. The app could be containerised and moved to ECS Fargate with minimal changes to the application code.

### Why SSM instead of SSH?

AWS Systems Manager Session Manager provides shell access without requiring inbound port 22 or managing SSH key pairs. The security group still allows port 22 for emergency access, but production deployments should remove that rule and rely exclusively on SSM.

### Why PM2 instead of systemd directly?

PM2 provides zero-downtime reloads (`pm2 reload`), which the deploy job uses to update the running application without dropping connections. It also provides structured log rotation and a process list that persists across reboots via `pm2 startup`.

### Why nginx in front of Node.js?

Node.js is single-threaded for I/O but not optimised for serving static files or managing many concurrent keep-alive connections. nginx handles both efficiently and provides a clean boundary where TLS termination, rate limiting, or caching can be added later without touching the application.

### Why OIDC for GitHub Actions?

OIDC eliminates long-lived AWS access keys stored as GitHub secrets. The trust policy is scoped to a specific repository and branch, so a compromised workflow in another repo cannot assume the role.

---

## Trade-offs Considered

| Decision | Alternative considered | Trade-off |
|----------|------------------------|-----------|
| Single EC2 instance | Auto Scaling Group | Simpler, but no HA. One instance failure = downtime. |
| Default VPC | Custom VPC with private subnets | Custom VPC is more secure (no direct internet on app server), but adds NAT Gateway cost (~$32/month). |
| gp3 root volume | EBS separate data volume | Separate data volume survives instance replacement; root volume does not. Acceptable for a stateless app. |
| `user_data_replace_on_change = true` | In-place provisioning | Instance is replaced on bootstrap changes (immutable infra). First deploy takes longer; rollback requires re-apply. |
| CloudWatch basic alarm | Full observability stack | A CPU alarm is the minimum viable monitoring. Production would add APM (Datadog, New Relic) and structured logging. |
| Port 22 open | Remove SSH ingress | Port 22 with CIDR restriction is left for emergency access. Should be removed once SSM is confirmed working. |

---

## Cost Awareness

Estimated monthly cost (us-east-1, on-demand pricing):

| Resource | SKU | Est. cost/month |
|----------|-----|-----------------|
| EC2 t4g.micro | On-demand | Free Tier (750 hrs/12 months), then ~$7.59 |
| Elastic IP | Attached to running instance | Free while attached |
| S3 (state + bundles) | Standard, < 1 GB | < $0.03 |
| DynamoDB (lock table) | On-demand, ~0 WCU/month | < $0.01 |
| CloudWatch Logs | ~100 MB/month | ~$0.05 |
| CloudWatch Metrics | 3 custom metrics | < $0.10 |
| Data transfer | < 1 GB/month | ~$0.09 |
| **Total** | | **< $1/month** (Free Tier) or **< $8/month** (post-Free-Tier) |

**Cost levers** — to reduce cost further:
- Use a Spot instance (~70% cheaper, requires a spot-aware PM2 config)
- Use a Savings Plan if committed to running for 1-3 years (~40% savings)
- Delete the Elastic IP when not in use (charged when unattached)

**Cost risks** — things that could cause unexpected spend:
- Forgetting to destroy the stack after the demo (`terraform destroy`)
- Enabling detailed monitoring (~$3.50/instance/month)
- Data transfer if the app receives significant traffic (first 100 GB/month free)

---

## Extending This Setup

### Add HTTPS / TLS

1. Register a domain (Route 53 or external)
2. Request an ACM certificate
3. Add an Application Load Balancer (terminates TLS)
4. Point the ALB target group at the EC2 instance

### Add a Database

Add an RDS instance (postgres, t3.micro) in the same VPC. Update the security group to allow the EC2 instance's SG to reach port 5432, and add the DB credentials to AWS Secrets Manager.

### Move to Containers

Replace the EC2 launch with an ECS Fargate task definition. The application code and tests require zero changes. Replace the SSM deploy step with an `aws ecs update-service` call.

### Add Staging Environment

Create a `staging` workspace in Terraform (`terraform workspace new staging`) and pass `environment = "staging"` as a variable. The GitHub Actions workflow can be extended to deploy to staging on PRs and production on merge.

---

## Useful Commands

```bash
# SSH via SSM (no key required)
aws ssm start-session --target $(cd terraform && terraform output -raw instance_id)

# View app logs
aws logs tail /cloud-deploy-demo/app --follow

# Check PM2 status on the instance
aws ssm send-command \
  --instance-ids $(cd terraform && terraform output -raw instance_id) \
  --document-name "AWS-RunShellScript" \
  --parameters '{"commands":["pm2 status"]}'

# Destroy all resources
cd terraform && terraform destroy
```

---

## License

MIT
# jenkins
