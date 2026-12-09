# Cloud Infrastructure

## Overview

This directory houses the Infrastructure as Code (IaC) configurations for deploying the Ostrich platform.

We support deployments to both **Google Cloud Platform (GCP)** and **Amazon Web Services (AWS)** using Terraform.
The GCP module is the functional one; the AWS module is currently a stub that provisions no resources.
This directory also holds the shared in-cluster Redis manifest (`redis-k8s.yaml`), used for local and GKE clusters.

## Directory Layout

```text
infrastructure/
├── README.md        # This documentation
├── redis-k8s.yaml   # In-cluster Redis Deployment + Service (redis-system)
├── aws/             # AWS-specific Terraform configurations (stub)
│   └── main.tf      # AWS entry point
└── gcp/             # GCP-specific Terraform configurations + Kubernetes manifests
    ├── main.tf      # GCP entry point
    └── *.yaml       # LiteLLM, Prometheus, dispatcher, sandbox warm pool, RBAC, network/egress policies
```

## Subdirectories & Boundaries

- aws: [./aws/README.md](./aws/README.md) - Terraform root module stub; pins `hashicorp/aws ~> 5.0`, `var.region` (default `us-east-1`), no resources.
- gcp: [./gcp/README.md](./gcp/README.md) - Terraform for VPC, Private Services Access, Memorystore Redis, GKE Autopilot, Artifact Registry, Workload Identity, and the Cloud Pub/Sub durable-delivery queue (`user-messages` topic, ordered `user-messages-dispatcher` subscription, `user-messages-dlq` dead-letter topic, `ostrich-dispatcher` service account and IAM). Also holds the Kubernetes manifests for LiteLLM (`ai-gateway`), Prometheus (`observability`), the dispatcher (`dispatcher-system`), and the agent-sandbox warm pool, RBAC, and ingress/egress policies (`sandbox-chat`).

## Local Configuration: `redis-k8s.yaml`

- `redis-k8s.yaml:Deployment redis` and `Service redis` - namespace `redis-system`, image `redis:7-alpine`, port 6379, 1 replica, requests 100m/128Mi, limits 200m/256Mi.
- Invariant: `redis-k8s.yaml` starts `redis-server --requirepass $(REDIS_PASSWORD)`, sourced from Secret `redis-auth` key `REDIS_PASSWORD`. The Secret is created out-of-band and never committed. Readiness and liveness probes run `redis-cli -a "$REDIS_PASSWORD" ping`.
- Invariant: the `redis-system` namespace and port 6379 must match the egress allowances in `gcp/sandbox-network-policy.yaml` and `gcp/sandbox-warmpool.yaml`.
- Invariant: `Makefile:dev-cluster` creates the `redis-system` namespace and applies this file but does not create the `redis-auth` Secret (it creates only `ostrich-llm`), so the Redis pod cannot start until `redis-auth` is created by hand in `redis-system`; the sandbox warm pool also needs a `redis-auth` Secret (key `REDIS_URL`) in `sandbox-chat`.
- Invariant: `Makefile:dev-backend` sets `REDIS_URL="redis://localhost:6380"` with no password, while this Deployment runs with `--requirepass`, so the local control plane's Redis commands fail with NOAUTH; the URL is a literal in the recipe, not a make variable.
- Side effect: no persistent volume is declared, so Redis data is lost on pod restart.
- Consumers: `Makefile:dev-cluster` applies it; `Makefile:dev-redis` port-forwards `svc/redis` to `localhost:6380`.

## Global Invariants

- Terraform `>= 1.5.0` for both modules (`aws/main.tf`, `gcp/main.tf`).
- No secret values live in this tree; every credential is a `secretKeyRef` to an out-of-band Secret (`redis-auth`, `ostrich-llm`, `litellm-secrets`, `dispatcher-config`).
- Terraform state, `.tfvars`, and `.terraform/` are gitignored (root `.gitignore`) and must not be committed.

## Global Side Effects

- Terraform state is local (no remote `backend` block in either module).
- `gcp/` provisions billable GCP resources (including Pub/Sub topics and subscriptions); `aws/` provisions none.

## Getting Started

### Prerequisites

- [Terraform](https://www.terraform.io/) (v1.5.0+) installed locally.
- Access credentials configured for the target cloud provider.

### Initializing and Applying Configuration

To deploy using either GCP or AWS:

1. Navigate to the cloud provider's directory:

   ```bash
   cd gcp
   # or
   cd aws
   ```

2. Initialize Terraform:

   ```bash
   terraform init
   ```

3. Plan the changes:

   ```bash
   terraform plan
   ```

4. Apply the changes:

   ```bash
   terraform apply
   ```

## System Verification

- Run: `terraform -chdir=infrastructure/gcp validate` (passes as of 2026-12-08)
- Run: `terraform -chdir=infrastructure/aws init && terraform -chdir=infrastructure/aws validate`
