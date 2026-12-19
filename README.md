# SwiftBite Infra — Cloud-Native Infrastructure on AWS (Terraform + EKS)

> Production-grade infrastructure for **SwiftBite**, a cloud-native microservices food-delivery platform.
> This repo holds **Terraform only**. Application code lives in [`swiftbite-food-delivery`](https://github.com/promise1991/swiftbite-food-delivery).

Built to prove, end-to-end, that infrastructure can be **secure, reviewable, and automated** — the way it is done in production teams.

---

## What This Repo Provisions

| Component | Detail |
|---|---|
| **EKS Cluster** | `swiftbite-eks` |
| **Region** | `eu-north-1` (single region to control cost) |
| **AWS Account** | `<AWS_ACCOUNT_ID>` (alias `opahdev`) |
| **VPC** | Private EKS nodes + public load-balancer subnets, NAT |
| **State** | S3 `swiftbite-terraform-state-<AWS_ACCOUNT_ID>` (partial backend config, bucket supplied at init) — versioned, encrypted (AES256), public access blocked |
| **Locking** | DynamoDB `swiftbite-terraform-lock` |
| **Namespace** | `swiftbitens` (created by app Helm charts, not here) |

No demo shortcuts. Nodes are private. No static AWS keys in CI.

---

## Repo Layout

```text
swiftbite-infra/
├── main.tf                  # Provider, EKS, VPC, backend
├── variables.tf             # Inputs
├── outputs.tf               # Cluster outputs
├── karpenter.tf             # Karpenter IAM/IRSA (controller not proven live)
├── backend.hcl.example      # Local backend config template
├── iam/                     # OIDC trust + plan/deploy policy JSON (placeholders)
└── .github/
    └── workflows/
        └── infra.yml        # Plan (PR) + Apply (production, gated)
```

---

## How The Pipeline Works

Two repos, two pipelines — the industry split:

```text
swiftbite-infra (this repo)          swiftbite-food-delivery (app repo)
Terraform only                       App code + Helm + Docker
   │                                     │
   ├── PR → Plan + Trivy + Plan comment  ├── PR → CI (Gitleaks + Trivy)
   └── main → production PR → Apply      └── main → CD (after CI succeeds)
```

### This repo — `infra.yml`

| Trigger | What happens |
|---|---|
| **Pull Request → `main`** | **Trivy IaC scan** + **Terraform Plan** (read-only role). Plan is posted as a PR comment. Nothing is created. |
| **PR `main` → `production`** | **Terraform Apply** (deploy role). Gated by approval + wait timer. This is the only step that spends money. |

### Why two roles?

| Role | Used for | Permissions |
|---|---|---|
| `github-actions-swiftbite-plan` | PR Plan | `ReadOnlyAccess` + `iam:GetRole` (self-check) + state read |
| `github-actions-swiftbite-deploy` | Apply to production | Least-privilege write, locked to `production` ref + environment |

GitHub OIDC is used — **no long-lived AWS access keys**. The deploy role trust uses the `@ID` subject format GitHub now sends (`repo:promise1991@<owner-id>/swiftbite-infra@<repo-id>:...`), not the plain `owner/repo` name.

### Approval gate

`production` GitHub Environment:
- **Required reviewer:** `dev-opah`
- **Wait timer:** 2 minutes

No Apply runs without a human approval. This prevents accidental EKS costs.

---

## Branching

| Branch | Purpose |
|---|---|
| `main` | Reviewed Terraform. Merges via PR only. |
| `production` | What is actually running in AWS. Merges from `main` via PR only. |
| `fix/*` / `feat/*` | Work branches. Open a PR into `main`. |

**Never push directly to `main` or `production`.** Every change goes Branch → PR → Review → Merge.

---

## Cost Control

EKS costs money while it runs. This repo is designed to be torn down when not demoing:

```bash
# Only when you are sure — destroys the cluster
terraform destroy
```

Clean up ECR images you no longer need. Keep everything in `eu-north-1`.

---

## Local Setup (Read-Only Check)

```bash
# 1. Use the right AWS profile — never hardcode keys
aws sts get-caller-identity --profile swiftbite-new
# Must show your account ID / opahdev

# 2. Init (backend is S3, no local state)
terraform init

# 3. Dry-run — shows what would change, creates nothing
terraform plan
```

> `main.tf` has **no `profile` block**. CI uses OIDC. Locally you use `--profile swiftbite-new` on the CLI, not in code.

---

## Security Checklist

- [x] Private EKS nodes + NAT
- [x] S3 backend encrypted, versioned, public blocked
- [x] DynamoDB state lock
- [x] OIDC only — no static keys in GitHub Actions
- [x] Least-privilege roles (Plan = read-only, Deploy = scoped write)
- [x] Trivy IaC scan on every PR
- [x] Plan posted as PR comment for review
- [x] Production Apply requires approval + wait timer
- [x] `concurrency` blocks two Applies at once
- [x] No secrets committed — Gitleaks in app repo CI

---

## Related

- **App repo:** [`promise1991/swiftbite-food-delivery`](https://github.com/promise1991/swiftbite-food-delivery) — 14 microservices, Helm, app CI/CD
- **Full title:** *Design and Implementation of SwiftBite: A Cloud-Native Microservices-Based Food Delivery Platform Using DevOps and AWS*

---

Built by **Promise Aragba Opah** — DevOps Engineer. Production patterns, not demos.
