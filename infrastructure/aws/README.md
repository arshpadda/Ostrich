# AWS Infrastructure

## Overview

Terraform root module for a future AWS deployment of Ostrich.
It is currently a stub.
It pins the Terraform and AWS provider versions, configures the provider region, and provisions no resources.
The only resource sketch (`aws_ecs_cluster.ostrich_cluster`) is commented out.

## Interface

- `main.tf:terraform.required_version` - requires Terraform `>= 1.5.0`.
- `main.tf:terraform.required_providers.aws` - `hashicorp/aws` at `~> 5.0`.
- `main.tf:provider "aws"` - region comes from `var.region`.
- `main.tf:variable "region"` - `string`, default `"us-east-1"`.
- No `output` blocks are declared.

## Invariants

- `main.tf:resource "aws_ecs_cluster" "ostrich_cluster"` is commented out, so `terraform apply` creates no AWS resources.
- `main.tf:variable "region"` is the only input, and it has a default, so the module plans without a tfvars file.

## Side Effects

- `terraform init` downloads the `hashicorp/aws` provider into a local `.terraform/` folder and writes `.terraform.lock.hcl`.
- `terraform apply` writes local state (`terraform.tfstate`) because no `backend` block is configured in `main.tf`.
- No cloud resources are created (see Invariants).

## Verification

- Run: `terraform -chdir=infrastructure/aws init && terraform -chdir=infrastructure/aws validate`
