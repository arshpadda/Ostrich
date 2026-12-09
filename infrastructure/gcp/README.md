# Google Cloud Platform Deployment

## Overview

This directory contains the Terraform configuration (`main.tf`) and Kubernetes manifests required to deploy the Ostrich infrastructure to Google Cloud Platform.

The deployment of the architecture follows a strict 6-phase rollout to ensure networking, state, and security boundaries are properly initialized before compute workloads are provisioned.

> **Scope note (code-verified):** `main.tf` implements Phases 1, 2, 4, and 5 plus the Redis part of Phase 3, and the Cloud Pub/Sub durable-delivery queue (section "Durable delivery: Cloud Pub/Sub inbound queue" in `main.tf`, design in `system_design/12_durable_delivery.md`).
> Cloud SQL, Firebase Data Connect, Cloud Run, and the Serverless VPC Connector are not defined anywhere in this directory.
> Istio is installed locally by `Makefile:dev-mesh` (Helm charts, version `ISTIO_VERSION`); there is no GKE install yet.
> The `main.tf` section comments use a different numbering ("Phase 2: Networking & Redis", "Phase 3: GKE & Workload Identity") than the phases below.

---

## The 6 Phases of Deployment

### Phase 1: Foundation & API Enablement

Before any physical resources are provisioned, Terraform enables the necessary Google Cloud APIs on the target project.
This includes the Compute Engine API, Kubernetes Engine API, Memorystore Redis API, Service Networking API, Artifact Registry API, and Cloud Pub/Sub API.
This phase ensures the project is legally and technically capable of hosting the subsequent resources.

### Phase 2: Network Infrastructure

A secure Virtual Private Cloud (VPC) named `ostrich-vpc` is created.
Crucially, this phase establishes **Private Services Access**.
Terraform allocates an internal IP block (`ostrich-redis-peering-alloc`) and creates a VPC peering connection directly into Google's managed services network.
This guarantees that our databases will never be exposed to the public internet.

### Phase 3: Data & State Persistence

With the private network established, the stateful services are provisioned.

- **Memorystore for Redis**: A 1GB Basic tier Redis instance is spun up to handle high-throughput Pub/Sub messaging between the Control Plane and the Sandbox pods. It is attached exclusively to the internal VPC.
- **Cloud SQL & Firebase Data Connect**: The PostgreSQL instance is provisioned to hold permanent user and workspace data, interfaced securely via Firebase. *(Not provisioned by `main.tf`; managed outside this directory.)*

### Phase 4: Compute Orchestration

**GKE Autopilot** is deployed as the execution arena (`ostrich-cluster`).
We use Autopilot to eliminate node management overhead - Google automatically provisions and scales the underlying compute instances based strictly on the pod resource requests we define.
Concurrently, the **Artifact Registry** (`ostrich-repo`) is created to securely house our proprietary Docker images.

### Phase 5: Identity & Security Boundaries

Security is woven into the infrastructure using **Workload Identity**.
Terraform creates a dedicated Google Cloud Service Account (`sandbox-agent-sa`) and grants it `roles/storage.objectAdmin` on the `ostrich-agent-workspaces` Cloud Storage bucket.
It then binds this GCP Service Account to a Kubernetes Service Account in the `sandbox-chat` namespace.
This cryptographic tie allows our ephemeral sandbox pods to authenticate to Cloud Storage password-lessly, eliminating the need to mount risky JSON keys.
*(The bucket itself is not created by `main.tf`; it must already exist.)*

### Durable Delivery: Cloud Pub/Sub

User messages are published by the control plane to the `user-messages` topic and consumed by the dispatcher through the ordered `user-messages-dispatcher` subscription (`main.tf` comment: ordering key = sandbox name).
Messages that exhaust 10 delivery attempts are dead-lettered to `user-messages-dlq`, which is retained for 7 days on the `user-messages-dlq-inspect` subscription.
Terraform creates a dedicated GCP Service Account (`ostrich-dispatcher`) with `roles/pubsub.subscriber` on the subscription, bound via Workload Identity to KSA `dispatcher-system/ostrich-dispatcher`.
The control plane's service account gets `roles/pubsub.publisher` on the topic only when `var.controlplane_service_account` is non-empty.

### Phase 6: Application Deployment

With the infrastructure cemented, the actual application code is deployed:

1. **Service Mesh**: Istio is installed with Istio's Helm charts (scripted for local minikube as `make dev-mesh`; GKE is not scripted yet), with sidecar injection on `sandbox-chat` so every sandbox pod runs an Envoy sidecar; the Kubernetes `NetworkPolicy` pair in `sandbox-network-policy.yaml` restricts sandbox egress ports and ingress (dispatcher only), and the Istio `ServiceEntry` (`istio-egress-policy.yaml`) allowlists external HTTPS hosts for Envoy.
2. **AI Gateway**: The LiteLLM proxy (`litellm-proxy.yaml`) is deployed to the `ai-gateway` namespace, acting as the Zero-Trust broker to Google Generative AI.
3. **Sandboxes**: `sandbox-warmpool.yaml` defines the agent-sandbox `SandboxTemplate` and `SandboxWarmPool` the control plane claims from; `controlplane-rbac.yaml` grants an in-cluster control plane rights on `SandboxClaim` objects.
   **Dispatcher**: `dispatcher.yaml` deploys the Pub/Sub consumer to the `dispatcher-system` namespace; it POSTs each message to the sandbox intake port 8080, and `sandbox-network-policy.yaml:sandbox-ingress-policy` admits only that namespace on that port.
4. **Observability**: `prometheus.yaml` deploys Prometheus to the `observability` namespace.
5. **Control Plane**: The FastAPI backend is packaged and deployed to **Google Cloud Run**, attached to the Serverless VPC Connector so it can speak privately to Redis. *(Not defined in this directory.)*

---

## Interface

### Terraform (`main.tf`)

- `main.tf:variable "project_id"` - `string`, required (no default).
- `main.tf:variable "region"` - `string`, default `"us-central1"`.
- `main.tf:terraform.required_version` - `>= 1.5.0`; `required_providers.google` is `hashicorp/google` `~> 5.0`.
- `main.tf:google_project_service.{artifactregistry_api, container_api, redis_api, compute_api, servicenetworking_api}` - API enablement.
- `main.tf:google_artifact_registry_repository.ostrich_repo` - Docker repo `ostrich-repo` in `var.region`.
- `main.tf:google_compute_network.main_vpc` - VPC `ostrich-vpc`, `auto_create_subnetworks = true`.
- `main.tf:google_compute_global_address.private_ip_alloc` - `ostrich-redis-peering-alloc`, `VPC_PEERING`, `/16`.
- `main.tf:google_service_networking_connection.default` - Private Services Access peering.
- `main.tf:google_redis_instance.cache` - `ostrich-redis`, `BASIC`, 1 GB, `PRIVATE_SERVICE_ACCESS`.
- `main.tf:google_container_cluster.primary` - `ostrich-cluster`, `enable_autopilot = true`.
- `main.tf:google_service_account.sandbox_sa` - `sandbox-agent-sa`.
- `main.tf:google_storage_bucket_iam_member.sandbox_gcs_access` - `roles/storage.objectAdmin` on bucket `ostrich-agent-workspaces`.
- `main.tf:google_service_account_iam_binding.workload_identity_binding` - `roles/iam.workloadIdentityUser` for `${project_id}.svc.id.goog[sandbox-chat/sandbox-agent-sa]`.
- `main.tf:variable "controlplane_service_account"` - `string`, default `""` (empty skips the publisher grant).
- `main.tf:google_project_service.pubsub_api` - enables `pubsub.googleapis.com`.
- `main.tf:data "google_project" "current"` - supplies the project number for the Pub/Sub service agent principal.
- `main.tf:google_pubsub_topic.user_messages` - topic `user-messages`, `message_retention_duration = "86400s"` (replay window).
- `main.tf:google_pubsub_subscription.user_messages_dispatcher` - `user-messages-dispatcher`, `enable_message_ordering = true`, ack deadline 30s, retention 86400s, retry backoff 2s-60s, `dead_letter_policy` to `user-messages-dlq` with `max_delivery_attempts = 10`.
- `main.tf:google_pubsub_topic.user_messages_dlq` - topic `user-messages-dlq`.
- `main.tf:google_pubsub_subscription.user_messages_dlq_inspect` - `user-messages-dlq-inspect`, retention 604800s (7 days), ack deadline 30s.
- `main.tf:google_service_account.dispatcher_sa` - `ostrich-dispatcher`.
- `main.tf:google_pubsub_subscription_iam_member.dispatcher_subscriber` - `roles/pubsub.subscriber` on `user-messages-dispatcher` for `dispatcher_sa`.
- `main.tf:google_service_account_iam_binding.dispatcher_workload_identity` - `roles/iam.workloadIdentityUser` for `${project_id}.svc.id.goog[dispatcher-system/ostrich-dispatcher]`.
- `main.tf:google_pubsub_topic_iam_member.controlplane_publisher` - `roles/pubsub.publisher` on `user-messages` for `var.controlplane_service_account`; `count = 0` when the variable is empty.
- `main.tf:google_pubsub_topic_iam_member.dlq_publisher` and `google_pubsub_subscription_iam_member.dlq_source_subscriber` - grant the Pub/Sub service agent (`service-<project_number>@gcp-sa-pubsub.iam.gserviceaccount.com`) publish on the DLQ topic and subscribe on the source subscription, as dead-lettering requires.
- No `output` blocks are declared.

### Kubernetes manifests

- `dispatcher.yaml:Namespace dispatcher-system`, `ServiceAccount ostrich-dispatcher` (annotated `iam.gke.io/gcp-service-account` with the `ostrich-dispatcher` GSA), `Deployment ostrich-dispatcher` - 2 replicas, image `ostrich-dispatcher:latest` from `ostrich-repo`, env `PROJECT_ID`, `PUBSUB_SUBSCRIPTION=user-messages-dispatcher`, liveness `GET /healthz` on 8081, requests 100m/128Mi, limits 500m/256Mi.
- `controlplane-rbac.yaml:ServiceAccount ostrich-controlplane`, `Role`/`RoleBinding ostrich-controlplane-claims` (namespace `sandbox-chat`) - verbs `get, list, watch, create, delete` on `extensions.agents.x-k8s.io/sandboxclaims`.
- `istio-egress-policy.yaml:ServiceEntry weather-api-egress` (namespace `sandbox-chat`) - `MESH_EXTERNAL`, `resolution: DNS`, HTTPS 443 to `wttr.in`, `pypi.org`, `files.pythonhosted.org`, `registry.npmjs.org`, `github.com`, `api.github.com`, `storage.googleapis.com`. A `TODO(prod)` comment notes the control plane's Cloud Run host is not yet listed, so sandbox reply callbacks fall back to live-only delivery and are not persisted.
- `litellm-proxy.yaml:ConfigMap litellm-config`, `Deployment litellm-proxy`, `Service litellm-proxy` (namespace `ai-gateway`) - image `ghcr.io/berriai/litellm:main-v1.40.14`, port 4000, model alias `gemini-2.5-flash`.
- `prometheus.yaml:ServiceAccount/ClusterRole/ClusterRoleBinding prometheus`, `ConfigMap prometheus-config`, `Deployment prometheus`, `Service prometheus` (namespace `observability`) - port 9090, scrape job `kubernetes-pods`.
- `sandbox-network-policy.yaml:NetworkPolicy sandbox-egress-policy` and `NetworkPolicy sandbox-ingress-policy` (namespace `sandbox-chat`, both `podSelector app: sandbox`).
- `sandbox-warmpool.yaml:SandboxTemplate ostrich-sandbox-template`, `SandboxWarmPool ostrich-warmpool` (namespace `sandbox-chat`, API `extensions.agents.x-k8s.io/v1beta1`) - container `agent-harness`, image `ostrich-sandbox:latest` (runs as UID 10001), `runtimeClassName: gvisor`, worker `securityContext` (non-root, no privilege escalation, all capabilities dropped), pod annotation `proxy.istio.io/config` (`holdApplicationUntilProxyStarts: true`, and `proxyMetadata.FORCE_IPTABLES_BINARY=legacy` because gVisor implements legacy iptables but not nftables), egress to `istio-system:15012` for the sidecar, container port `intake` 8080 (`POST /deliver`), `METRICS_PORT=8000`, 1Gi `workspace` PVC at `/workspace`.

## Invariants

- `main.tf:google_redis_instance.cache` depends on `google_service_networking_connection.default`; Redis is reachable only over the private peering (`connect_mode = "PRIVATE_SERVICE_ACCESS"`).
- `main.tf:google_project_service.*` set `disable_on_destroy = false`, so `terraform destroy` leaves the APIs enabled.
- `main.tf:google_service_account_iam_binding.workload_identity_binding` is authoritative for `roles/iam.workloadIdentityUser` on `sandbox-agent-sa`: any member not listed is removed on apply.
- The Workload Identity member hardcodes KSA `sandbox-chat/sandbox-agent-sa`; no manifest or source file in this repository creates or references that KSA (only `main.tf`), and `sandbox-warmpool.yaml` sets no `serviceAccountName`.
- `sandbox-warmpool.yaml:SandboxWarmPool ostrich-warmpool` must keep `metadata.name` and namespace in sync with `backend/src/controlplane/core/config.py:SANDBOX_WARMPOOL` (`ostrich-warmpool`) and `SANDBOX_NAMESPACE` (`sandbox-chat`).
- `sandbox-warmpool.yaml` comment: the worker keys its Redis channel off its own hostname (Sandbox/pod name).
- `sandbox-warmpool.yaml:spec.networkPolicyManagement: Managed` - the controller default-denies egress except DNS (kube-system 53), Redis (redis-system 6379), LiteLLM (ai-gateway 4000), TCP 8001, and TCP 443. The 8001 rule is the local-only reply callback to the host control plane (`make dev-backend`); the 443 rule is marked local-only direct-LLM and should be dropped for gateway-only production egress. The managed `networkPolicy` declares no ingress rules.
- `sandbox-network-policy.yaml:sandbox-egress-policy` allows egress only to DNS (kube-system 53), redis-system 6379, ai-gateway 4000, istio-system 15012, and any TCP 443.
- `sandbox-network-policy.yaml:sandbox-ingress-policy` allows ingress only from namespace `dispatcher-system` on TCP 8080.
- Both policies in `sandbox-network-policy.yaml` select `app: sandbox`, but `sandbox-warmpool.yaml:podTemplate` declares no `metadata.labels`, and no file in this repository sets `app: sandbox`; unless the agent-sandbox controller adds that label, neither policy applies to warm pool pods.
- Port 8080 must agree across `sandbox-warmpool.yaml` (`intake`), `sandbox-network-policy.yaml:sandbox-ingress-policy`, `sandbox/src/main.py:INTAKE_PORT`, and `dispatcher/src/main.py` default `SANDBOX_URL_TEMPLATE` (`http://{sandbox_name}.sandbox-chat.svc.cluster.local:8080/deliver`); `dispatcher.yaml` does not override `SANDBOX_URL_TEMPLATE`.
- Subscription name `user-messages-dispatcher` must agree across `main.tf:google_pubsub_subscription.user_messages_dispatcher`, `dispatcher.yaml` env `PUBSUB_SUBSCRIPTION`, and `dispatcher/src/main.py` default.
- The dispatcher identity chain must agree: `main.tf:google_service_account.dispatcher_sa` (`ostrich-dispatcher`), `main.tf:google_service_account_iam_binding.dispatcher_workload_identity` (`dispatcher-system/ostrich-dispatcher`), and `dispatcher.yaml:ServiceAccount ostrich-dispatcher` annotation.
- `dispatcher.yaml` hardcodes a project ID in the GSA annotation, image path, and `PROJECT_ID` env; it is not derived from `var.project_id` and must be edited per project.
- `main.tf:google_service_account_iam_binding.dispatcher_workload_identity` is authoritative for `roles/iam.workloadIdentityUser` on `ostrich-dispatcher`, like the sandbox binding.
- Secrets are referenced, never committed. They must be created out-of-band:
  - `redis-auth` keys `REDIS_URL` (sandbox-chat, `sandbox-warmpool.yaml`).
  - `ostrich-llm` key `GEMINI_API_KEY` (sandbox-chat, `sandbox-warmpool.yaml`).
  - `litellm-secrets` keys `GEMINI_API_KEY` and `LITELLM_MASTER_KEY` (ai-gateway, `litellm-proxy.yaml`).
  - `dispatcher-config` keys `DATABASE_URL` and `CALLBACK_SIGNING_SECRET` (dispatcher-system, `dispatcher.yaml`).
- `sandbox-warmpool.yaml` injects `GEMINI_API_KEY` and does not set `LITELLM_PROXY_URL`, so `sandbox/src/agent.py` takes the direct-Gemini path (it uses the gateway only when `LITELLM_PROXY_URL` is set or `GEMINI_API_KEY` is absent).
- Warm pool pods carry no `prometheus.io/*` annotations, so the `prometheus.yaml` `kubernetes-pods` job does not scrape their `METRICS_PORT=8000` endpoint.
- `controlplane-rbac.yaml` is only needed for an in-cluster control plane; a local control plane uses the developer kubeconfig (file header comment).

## Side Effects

- `terraform apply` enables six GCP APIs and creates billable resources: Artifact Registry repo, VPC, global address, service networking peering, Memorystore Redis, GKE Autopilot cluster, two Pub/Sub topics, two Pub/Sub subscriptions, and two service accounts (`sandbox-agent-sa`, `ostrich-dispatcher`).
- `terraform apply` grants topic- and subscription-level Pub/Sub IAM to the Google-managed Pub/Sub service agent (`dlq_publisher`, `dlq_source_subscriber`) and, if `var.controlplane_service_account` is set, to the control plane SA (`controlplane_publisher`).
- `terraform plan` reads project metadata via `data.google_project.current`.
- `terraform apply` mutates IAM on the pre-existing bucket `ostrich-agent-workspaces` (`google_storage_bucket_iam_member.sandbox_gcs_access`).
- Terraform state is local (no `backend` block in `main.tf`); `terraform.tfstate`, `terraform.tfvars`, and `.terraform/` are gitignored and may contain secrets.
- `kubectl apply -f prometheus.yaml` creates cluster-scoped `ClusterRole`/`ClusterRoleBinding prometheus` with read on nodes, pods, services, endpoints, ingresses, and `/metrics`.
- `kubectl apply -f dispatcher.yaml` runs 2 dispatcher replicas that pull from Pub/Sub, read `DATABASE_URL` to validate the user/sandbox pairing (file header comment), and POST to sandbox pods on port 8080.
- `kubectl apply -f sandbox-warmpool.yaml` keeps `replicas: 2` warm sandbox pods running continuously (each requests 250m CPU / 256Mi) plus a 1Gi PVC per sandbox.
- `litellm-proxy.yaml` makes outbound calls to Gemini using `GEMINI_API_KEY`; sandboxes in local mode call Gemini directly (`sandbox-warmpool.yaml` `GEMINI_API_KEY` env).
- `Makefile:dev-cluster` (repo root) applies `sandbox-warmpool.yaml` against a local minikube cluster; it does not apply `sandbox-network-policy.yaml` or `dispatcher.yaml` (locally, `Makefile:dev-dispatcher` runs the dispatcher on the host via `kubectl proxy`).

## Usage

To execute the deployment, ensure your Google Cloud CLI is authenticated and billing is enabled on your project (`var.project_id`).

```bash
# Initialize the Terraform state
terraform init

# Review the deployment plan
terraform plan

# Execute the 6 phases
terraform apply
```

## Verification

- Run: `terraform -chdir=infrastructure/gcp validate` (passes as of 2026-12-08)
- Run: `kubectl apply --dry-run=client -f infrastructure/gcp/` (CRD-backed kinds such as `SandboxTemplate` and `ServiceEntry` need the agent-sandbox and Istio CRDs installed)
