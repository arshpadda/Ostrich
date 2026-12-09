# Ostrich Application

Core Python application code for the Ostrich platform.

## Overview
`backend/` is the `ostrich-app` project (`pyproject.toml`): the FastAPI control plane plus its Aerich database migrations.
It has no source files of its own; code lives in `src/` and schema history in `migrations/`.
The control plane authenticates users with Firebase, stores data in Postgres through Tortoise ORM, claims a per-user Kubernetes sandbox, and bridges WebSocket chat to the sandbox.
User messages are committed with a transactional outbox row and published to Cloud Pub/Sub by the outbox relay (`src/controlplane/services/outbox.py`), and a separate dispatcher delivers them to the sandbox over HTTP.
The sandbox's final reply arrives through the token-authenticated `POST /internal/sandbox/reply` (`src/controlplane/routers/sandbox_callback.py:sandbox_reply`), which persists it before pushing it live.
Redis pub/sub carries only live `token`/`tool_call`/final reply frames and `cancel`.
See `system_design/12_durable_delivery.md` at the repository root.

## Subdirectories & Boundaries
- src: [./src/README.md](./src/README.md) - Entry point `src/main.py:start` and the `controlplane` FastAPI app (`/users`, `/chat`, `/ws/chat`, `/internal/sandbox/reply`, `/livez`, `/readyz`, `/health`).
- migrations: [./migrations/README.md](./migrations/README.md) - Aerich migration history for the `users`, `chat_messages` (including the unique `in_reply_to` column), `sandbox_sessions`, `outbox_messages`, and `aerich` tables, configured by `[tool.aerich]` in `pyproject.toml`.
- tests (not documented here): pytest suite; `tests/conftest.py` sets `PROJECT_ID=test`, `DATABASE_URL=sqlite://:memory:`, and `GENERATE_SCHEMAS=True`.
- scripts (not documented here): ad hoc manual scripts named `test_*.py`.

## Development

Use [uv](https://github.com/astral-sh/uv) to manage dependencies:

```bash
# Sync dependencies
uv sync

# Run tests
uv run pytest tests
```

Run the tests with the `tests` path.
A bare `uv run pytest` still fails: it also collects `scripts/test_db.py`, which imports the removed module `src.controlplane.db` and stops collection with an error (re-checked 2026-12-08).
`pytest.ini` sets `asyncio_mode = auto`, but `pytest-asyncio` is not a dev dependency, so pytest warns `Unknown config option: asyncio_mode`.

To run the control plane locally against the dev cluster, use `make dev-backend` from the repository root.
It serves `src.controlplane.server:app` on port 8001 with a local SQLite database and `GENERATE_SCHEMAS=true`, and sets `CONTROLPLANE_PUBLIC_URL=http://host.minikube.internal:8001` so the sandbox can reach the reply callback.
The repository `Makefile` also has `dev-pubsub`, `dev-pubsub-init`, and `dev-dispatcher` targets for the local Pub/Sub path.

## Docker Local Execution

To containerize and run the application locally:

### 1. Build the Docker Image
The Dockerfile is `backend.Dockerfile` at the repository root, and it copies `backend/...` paths, so build from the repository root:
```bash
docker build -f backend.Dockerfile -t ostrich-app .
```

### 2. Run the Container
Run the container forwarding port `8000`:
```bash
docker run -d --name ostrich-container -p 8000:8000 ostrich-app
```
The container runs `python -m src.main`.
Startup calls `init_firebase()`, which requires the `PROJECT_ID` environment variable, so pass it with `-e PROJECT_ID=<project>` (plus `DATABASE_URL` and `REDIS_URL` as needed).

### 3. Verify Endpoint
Test the container health API:
```bash
curl -i http://localhost:8000/health
```
Use `/livez` for liveness and `/readyz` for a database and Redis readiness check.

### 4. Cleanup
Stop and remove the container:
```bash
docker stop ostrich-container
docker rm ostrich-container
```

## Configuration
Settings come from environment variables and `../.env` (`src/controlplane/core/config.py:Settings`).

| Variable | Default |
| --- | --- |
| `DATABASE_URL` | `postgres://postgres:postgres@localhost:5433/ostrich` |
| `REDIS_URL` | `redis://localhost:6380` |
| `GEMINI_API_KEY` | `""` |
| `GENERATE_SCHEMAS` | `False` |
| `SANDBOX_NAMESPACE` | `sandbox-chat` |
| `SANDBOX_WARMPOOL` | `ostrich-warmpool` |
| `SANDBOX_KUBE_CONTEXT` | `""` (in-cluster config, else current kubeconfig context) |
| `SANDBOX_CLAIM_TIMEOUT_SECONDS` | `30` |
| `SANDBOX_KUBE_REQUEST_TIMEOUT_SECONDS` | `10` |
| `PROJECT_ID` | `""` (Pub/Sub project for `publish_user_message`) |
| `PUBSUB_TOPIC` | `user-messages` |
| `CONTROLPLANE_PUBLIC_URL` | `http://localhost:8001` (base of the `callback_url` sent with each message) |
| `CALLBACK_SIGNING_SECRET` | `""` (shared with the dispatcher; empty makes every reply callback fail with 401) |

`src/controlplane/core/auth.py:init_firebase` reads `PROJECT_ID` from the raw environment (not from `Settings`), and `OTEL_EXPORTER_OTLP_ENDPOINT` (read by `src/controlplane/core/logging_config.py:setup_logging`) is read directly from the environment.
`PUBSUB_EMULATOR_HOST` is honoured by the `google-cloud-pubsub` client for local development (`config.py` comment).

## Dependencies
All third-party imports of `src/` are declared in `pyproject.toml` `[project].dependencies`, including `prometheus-fastapi-instrumentator`, the `opentelemetry-*` packages (`opentelemetry-api`, `opentelemetry-sdk`, `opentelemetry-exporter-otlp`, `opentelemetry-instrumentation-fastapi`), and `google-cloud-pubsub`.
