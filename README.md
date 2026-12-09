# Ostrich Monorepo Blueprint
![alt text](image.png)
Welcome to the **Ostrich** monorepo.
Ostrich is a cloud-native GenAI chat platform.
It separates the Control Plane (FastAPI) from isolated, per-user AI Sandboxes (LangGraph) that run on Kubernetes.

## System Overview

Ostrich uses a microservice architecture deployed on Kubernetes:

1. **Backend (Control Plane)**: A `FastAPI` service that handles Firebase authentication, PostgreSQL storage (via `TortoiseORM` and Aerich migrations), and sandbox lifecycle. It claims a pre-warmed sandbox per user by creating an agent-sandbox `SandboxClaim` (`backend/src/controlplane/services/orchestrator.py:claim_sandbox`) and deletes the claim on disconnect (`release_sandbox`).
2. **Frontend**: A React 19 single-page app built with `Vite`. It signs users in with Google via Firebase Auth and chats over a WebSocket to the control plane (`frontend/src/hooks/useChatSocket.ts:useChatSocket`).
3. **Sandbox (Data Plane)**: Warm-pool worker pods running a `LangGraph` ReAct agent (`sandbox/src/main.py:main`). Each user is served by one claimed pod.
4. **AI Gateway**: A `LiteLLM Proxy` in the `ai-gateway` namespace (`infrastructure/gcp/litellm-proxy.yaml`). The sandbox uses it when `LITELLM_PROXY_URL` is set (`sandbox/src/agent.py:_build_llm`). The only warm pool manifest (`infrastructure/gcp/sandbox-warmpool.yaml`) currently injects `GEMINI_API_KEY` and sets no `LITELLM_PROXY_URL`, so sandboxes call Gemini directly and the gateway path is not wired up yet. Sandbox egress is limited by the controller-managed policy in `sandbox-warmpool.yaml`; `infrastructure/gcp/sandbox-network-policy.yaml` selects `app: sandbox`, a label the warm pool pods do not carry.
5. **Observability**: A Kubernetes `Prometheus` deployment (`infrastructure/gcp/prometheus.yaml`) scrapes pods annotated `prometheus.io/scrape`. The Control Plane exposes `/metrics` (`prometheus-fastapi-instrumentator`) and each Sandbox exposes an OpenTelemetry Prometheus reader on `METRICS_PORT` (default 8000), but no workload carries the scrape annotations yet, and the Control Plane runs on Cloud Run outside the cluster.

6. **Dispatcher**: A separate service (`dispatcher/`) that pulls user messages from the Cloud Pub/Sub topic `user-messages`, checks that the user has an active `SandboxSession` on the target sandbox, and POSTs each message to the sandbox's `/deliver` intake.

### Message flow

User messages and final bot replies travel over durable paths.
Streaming frames and cancel stay on Redis.
See `system_design/12_durable_delivery.md` for the full design.

```text
Browser --WS /ws/chat--> controlplane routers/ws.py
                           | 1. save ChatMessage + OutboxMessage (one Postgres transaction)
                           | 2. outbox relay (services/outbox.py) publishes to Pub/Sub topic user-messages (ordering key = sandbox name)
                           v
                         Cloud Pub/Sub --pull--> dispatcher src/main.py
                                                   | 3. check active SandboxSession
                                                   | 4. POST http://<sandbox>:8080/deliver (with callback token)
                                                   v
                                                 sandbox src/main.py (intake queue, one turn at a time)
                                                   | token / tool_call frames --PUBLISH channel:sandbox:<name>--> Redis
                                                   | 5. final reply: POST /internal/sandbox/reply (retried)
                                                   v
                         controlplane routers/sandbox_callback.py: save reply, then PUBLISH to Redis
Browser <--WS-- ws.py:listen_to_redis <--SUBSCRIBE channel:sandbox:<name>-- Redis
```

Cancel skips the queue: the control plane publishes `{"type": "cancel"}` directly on `channel:sandbox:<sandbox name>`, where the sandbox name is the claimed pod's hostname.

## Repository Structure

```text
Ostrich/
├── .github/workflows/      # CI (ruff, pytest for backend and sandbox) and Cloud Run deploy
├── backend/                # FastAPI Control Plane
│   ├── src/                # Application source code (src.main, src.controlplane)
│   ├── migrations/         # Aerich migrations for the Tortoise "models" app
│   ├── scripts/            # Diagnostic scripts (not part of the test suite)
│   ├── tests/              # Pytest suite
│   └── pyproject.toml      # uv dependencies and ruff configuration
├── frontend/               # React / Vite application
├── sandbox/                # LangGraph agent worker
│   ├── src/                # main.py (Redis pub/sub loop), agent.py, tools.py, protocol.py
│   ├── cli.py              # Local interactive REPL around the agent
│   └── pyproject.toml      # uv dependencies
├── dispatcher/             # Pub/Sub consumer that delivers user messages to sandbox pods
├── dataconnect/            # Firebase Data Connect schema and example connector
├── infrastructure/         # Terraform and Kubernetes manifests
│   ├── gcp/                # GKE, Memorystore, LiteLLM Proxy, Prometheus, warm pool, network policies
│   ├── aws/                # Terraform stub (provisions nothing yet)
│   └── redis-k8s.yaml      # In-cluster Redis used for control plane <-> sandbox pub/sub
├── system_design/          # Design notes and diagrams
├── backend.Dockerfile      # Control plane image (build from repo root)
├── sandbox.Dockerfile      # Sandbox worker image (build from repo root)
├── dispatcher.Dockerfile   # Dispatcher image (build from repo root)
├── Makefile                # Local minikube dev workflow and Cloud Run deploy
└── .pre-commit-config.yaml # Local git hooks for PEP-8 compliance
```

## Subdirectories & System Boundaries

- backend: [./backend/README.md](./backend/README.md) - FastAPI control plane: `/users`, `/chat`, WebSocket `/ws/chat`, `/livez`, `/readyz`, `/health`, `/metrics`; Tortoise models `User`, `ChatMessage`, `SandboxSession`; SandboxClaim lifecycle.
- frontend: [./frontend/README.md](./frontend/README.md) - React SPA: Firebase Google sign-in, chat history over HTTP, streaming chat over WebSocket.
- sandbox: [./sandbox/README.md](./sandbox/README.md) - Agent worker: receives user messages on its HTTP `/deliver` intake, runs one LangGraph turn at a time, streams `token` and `tool_call` frames on Redis, and posts the final reply to the control plane callback.
- dispatcher: [./dispatcher/README.md](./dispatcher/README.md) - Pub/Sub consumer: validates the user and sandbox pairing, mints a per-delivery callback token, and delivers each message to the sandbox; acks only on success, dead-letters after repeated failures.
- dataconnect: [./dataconnect/README.md](./dataconnect/README.md) - Firebase Data Connect service `ostrich` (schema, example connector, seed data). Its generated client in `frontend/src/dataconnect-generated` is not imported by any frontend source yet.
- infrastructure: [./infrastructure/README.md](./infrastructure/README.md) - Terraform for GCP (and an AWS stub) plus Kubernetes manifests for Redis, LiteLLM, Prometheus, RBAC, network policy, and the sandbox warm pool.
- system_design: design documents only (no contract file).

## Global Invariants

- The Redis channel name is `channel:sandbox:<sandbox name>` on both sides (`backend/src/controlplane/routers/ws.py:websocket_endpoint`, `sandbox/src/main.py:CHANNEL_NAME`). The sandbox name comes from `SandboxClaim.status.sandbox.name` and must equal the pod hostname (`sandbox/src/main.py:SANDBOX_ID`).
- User messages are saved to Postgres together with an outbox row (`backend/src/controlplane/routers/ws.py:websocket_endpoint`), and only the outbox relay publishes them to Pub/Sub (`backend/src/controlplane/services/outbox.py`), so a committed message survives a Pub/Sub outage or a control plane restart. Inbound delivery is at-least-once; the sandbox dedupes on `message_id` (`sandbox/src/delivery.py`).
- The Pub/Sub ordering key is the sandbox name, so messages for one sandbox are delivered in order (`backend/src/controlplane/services/publisher.py`).
- The final bot reply is written to Postgres by `backend/src/controlplane/routers/sandbox_callback.py` before it is pushed on Redis. `ChatMessage.in_reply_to` is unique, so a retried callback stores the reply once.
- The reply callback is authenticated with an HMAC token over the sandbox name, message id, and expiry, signed with `CALLBACK_SIGNING_SECRET`, which only the control plane and dispatcher know (`backend/src/controlplane/core/delivery_token.py`, `dispatcher/src/tokens.py`). If the secret is unset, every callback is rejected.
- Redis carries only `token`, `tool_call`, `system`, `error`, cancel, and the live copy of the final reply; none of it is persisted from Redis (`backend/src/controlplane/routers/ws.py:listen_to_redis`).
- `backend/src/controlplane/core/config.py:Settings.SANDBOX_WARMPOOL` and `SANDBOX_NAMESPACE` must match the `SandboxWarmPool` name and namespace in `infrastructure/gcp/sandbox-warmpool.yaml` (`ostrich-warmpool` in `sandbox-chat`).
- One claim per user: the claim name is deterministic (`backend/src/controlplane/services/orchestrator.py:_claim_name` returns `claim-{user_id}`), so a reconnect reuses the existing claim.
- Redis pub/sub does not buffer messages. A streaming frame published while the browser's socket is not subscribed is lost; the final reply is still in history.
- Sandbox conversation history lives only in worker memory (`sandbox/src/main.py:main` `state`). It is lost when the claim is deleted and is not reloaded from `ChatMessage` rows.
- `frontend/src/dataconnect-generated` is auto-generated from `dataconnect/example/connector.yaml`; do not hand-edit it.

## Global Side Effects

- PostgreSQL writes from the control plane: `users`, `chat_messages`, `sandbox_sessions` (`backend/src/controlplane/database/models.py`).
- Kubernetes API: the control plane creates, reads, and deletes `SandboxClaim` objects (`extensions.agents.x-k8s.io/v1beta1`) in `SANDBOX_NAMESPACE`, which starts and tears down sandbox pods.
- Cloud Pub/Sub: the control plane publishes to topic `user-messages`; the dispatcher pulls from its ordered subscription; undeliverable messages go to `user-messages-dlq` (`infrastructure/gcp/main.tf`).
- HTTP from the dispatcher to each sandbox's `/deliver` intake (port 8080), and from each sandbox to the control plane's `POST /internal/sandbox/reply`.
- Redis pub/sub traffic between the control plane and the sandboxes for streaming frames and cancel.
- Sandbox tools run shell commands, read and write the workspace, call `wttr.in`, and upload the workspace to GCS (`sandbox/src/tools.py`).
- LLM calls go to Gemini, directly or through the LiteLLM proxy (`sandbox/src/agent.py:_build_llm`).
- Firebase Auth token verification on every HTTP request and WebSocket connect (`backend/src/controlplane/core/auth.py:get_current_user`, `backend/src/controlplane/routers/ws.py:verify_ws_token`).
- `terraform apply` in `infrastructure/gcp` creates billable GCP resources.

## Getting Started

### Prerequisites

- Python 3.10+ for the backend, 3.11+ for the sandbox (`requires-python` in each `pyproject.toml`)
- [uv](https://github.com/astral-sh/uv) for dependency management
- Docker & Kubernetes (e.g., `kind`, `minikube`, or Docker Desktop)

### 1. Code Quality & Pre-commit Hooks

Ostrich enforces PEP-8 standards using `ruff`. Before committing any code, ensure you have the git hooks installed:
```bash
uv tool install pre-commit
pre-commit install
```

### 2. Local Backend Setup

To run the FastAPI Control Plane locally:
```bash
cd backend
# Sync and create virtual environment
uv sync

# Run the application (binds 0.0.0.0:8000 with reload)
uv run python -m src.main
```

For the full local stack on minikube, see `make help` (`dev-cluster`, `dev-mesh` for Istio sidecars, `dev-redis`, `dev-backend`, `dev-frontend`).

### 3. Kubernetes Infrastructure

The Control Plane claims Sandbox pods from a warm pool in the `sandbox-chat` namespace. You must deploy the foundational infrastructure first:

```bash
# 1. Deploy Redis (Used for Pub/Sub between Control Plane and Sandboxes)
#    Requires the redis-auth secret (see the comment in infrastructure/redis-k8s.yaml)
kubectl apply -f infrastructure/redis-k8s.yaml

# 2. Deploy the AI Gateway
export $(grep -v '^#' .env | xargs)
kubectl create namespace ai-gateway
kubectl create secret generic litellm-secrets \
  --from-literal=GEMINI_API_KEY=$GEMINI_API_KEY \
  --from-literal=LITELLM_MASTER_KEY=$LITELLM_MASTER_KEY \
  -n ai-gateway
kubectl apply -f infrastructure/gcp/litellm-proxy.yaml
kubectl apply -f infrastructure/gcp/sandbox-network-policy.yaml

# 3. Deploy Prometheus Observability
kubectl apply -f infrastructure/gcp/prometheus.yaml
```

## API Documentation

The control plane exposes the following core endpoints. Interactive documentation is available at `http://localhost:8000/docs`.

### Websockets (Chat)
- `WS /ws/chat?token=<TOKEN>`: Opens a persistent WebSocket connection. The backend authenticates the user and claims a warm Sandbox pod from the pool. User messages are saved with an outbox row and published to Cloud Pub/Sub by the outbox relay; streaming frames and the final reply come back over the Redis channel.

### Internal (sandbox callback)
- `POST /internal/sandbox/reply`: Called by a sandbox with its per-delivery callback token to store the final reply and push it live. Returns 401 for a bad or expired token.

### Users (Firebase Auth Required)
- `POST /users/`: Create a new PostgreSQL user profile.
- `GET /users/me`: Retrieve the authenticated profile.
- `GET /users/{user_id}`, `PUT /users/{user_id}`, `DELETE /users/{user_id}`: Read, update, or delete your own profile (403 for other users).

### Chat History (Firebase Auth Required)
- `GET /chat/?limit=&offset=`: Page through the caller's chat messages (limit 1-200, default 50).
- `POST /chat/`: Store a chat message.

### Health & Metrics
- `GET /livez`: Liveness probe (no I/O).
- `GET /readyz`: Readiness probe; 503 if the database or Redis check fails.
- `GET /health`: Basic health check.
- `GET /metrics`: Prometheus scraping endpoint for Control Plane metrics.

## System Verification

- Backend: `cd backend && uv run pytest tests/ -v`
- Sandbox: `cd sandbox && uv run pytest tests/ -v`
- Dispatcher: `cd dispatcher && uv run pytest`
- Frontend: `cd frontend && npm run build`
- Terraform (GCP): `terraform -chdir=infrastructure/gcp validate`
