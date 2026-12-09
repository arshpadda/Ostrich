# Drift Report - 2026-12-08

Scope: the 26 EGM contract files created or corrected by `egm-bootstrap` on 2026-12-08, checked against `main` at `b9f94be` (after the Cloud Pub/Sub durable delivery change).
Method: every `file:symbol` reference was checked against the source (automated), every top-level symbol in each source file was checked for a mention in its directory's README (automated), and behavioral claims were spot-checked by reading the code.
Each README now states the current behavior; the items below are places where the code or manifests diverge from the intended design, or are inconsistent with each other.
Only differences are listed.

## README.md

- Observability is not wired up. `infrastructure/gcp/prometheus.yaml` job `kubernetes-pods` keeps only pods annotated `prometheus.io/scrape`, and no workload (sandbox warm pool, dispatcher) carries that annotation. The control plane runs on Cloud Run, outside the cluster Prometheus.
- The AI Gateway path is not used. `infrastructure/gcp/sandbox-warmpool.yaml` injects `GEMINI_API_KEY` and sets no `LITELLM_PROXY_URL`, so `sandbox/src/agent.py:_build_llm` calls Gemini directly with the key inside the pod. No manifest configures sandboxes to use `ai-gateway:4000`.
- Sandbox conversation history lives only in worker memory (`sandbox/src/main.py:main` `state`). It is lost when the claim is deleted and is not reloaded from `ChatMessage` rows, even though every user message and reply is now durable in Postgres.

## backend/README.md

- `backend/scripts/test_db.py` imports `src.controlplane.db` and `src.controlplane.models`, which no longer exist, so a bare `uv run pytest` fails at collection. CI avoids it by running `pytest tests/`.
- `backend/pytest.ini` sets `asyncio_mode = auto`, but `pytest-asyncio` is not a dependency, so pytest warns `Unknown config option: asyncio_mode`.
- `core/config.py:Settings.CONTROLPLANE_PUBLIC_URL` defaults to `http://localhost:8001`, but `src/main.py:start` and the Docker image serve on port 8000. Outside `make dev-backend` (which overrides it) the `callback_url` sent with each message points at the wrong port.
- `core/auth.py:init_firebase` reads `os.environ["PROJECT_ID"]`, while `core/config.py:Settings.PROJECT_ID` (used by `services/publisher.py`) also reads `../.env`. A `PROJECT_ID` set only in `.env` works for Pub/Sub but raises `KeyError` at Firebase init.
- Resolved since the first report: `prometheus-fastapi-instrumentator`, the `opentelemetry-*` packages, and `google-cloud-pubsub` are now declared in `backend/pyproject.toml`.

## backend/migrations/README.md

No drift detected.

## backend/migrations/models/README.md

No drift detected.

## backend/src/README.md

No drift detected.

## backend/src/controlplane/README.md

No drift detected.

## backend/src/controlplane/core/README.md

- Coverage gap: `auth.py:_verify_id_token` (the sync helper run in a thread) is described through the library call `firebase_admin.auth.verify_id_token`, not by name.

## backend/src/controlplane/database/README.md

No drift detected.

## backend/src/controlplane/routers/README.md

- `ws.py:websocket_endpoint` reads `parsed["content"]` without a check. A `{"type": "user_message"}` frame with no `content` raises an uncaught `KeyError`, which ends the receive loop and releases the session and the sandbox.
- `chat.py:create_message` (`POST /chat/`) stores a user message but never publishes it, so a message sent that way is never answered. Only the WebSocket path delivers messages to a sandbox.

## backend/src/controlplane/services/README.md

No drift detected.

## dispatcher/README.md

No drift detected.

## dispatcher/src/README.md

- `dispatch.py:handle` acks only on exactly HTTP `202`. Any other 2xx (for example `200` or `204`) is treated as a failure and redelivered until dead-lettered. This matches `sandbox/src/delivery.py` today, but the contract is stricter than "2xx".
- `main.py:_serve_health` never clears its `alive` flag, so `/healthz` keeps returning 200 after the subscriber future fails, until the process exits.
- `main.py` default `SANDBOX_URL_TEMPLATE` targets `http://{sandbox_name}.sandbox-chat.svc.cluster.local:8080/deliver`, which needs a per-sandbox Service DNS name. Nothing in `infrastructure/` creates one; `system_design/12_durable_delivery.md` lists this as unconfirmed.

## dispatcher/scripts/README.md

No drift detected.

## dataconnect/README.md

- Architectural divergence: the Data Connect schema defines its own `User` and `Sandbox` tables in Cloud SQL database `fdcdb`, separate from the control plane's Tortoise tables. No running component reads or writes them: the backend uses Tortoise, and the frontend never imports `@dataconnect/generated`.

## dataconnect/schema/README.md

- `Sandbox`, `Asset`, `Collaborator`, and `SandboxActivity` model a shared canvas of positioned assets. No code in `backend/`, `sandbox/`, `dispatcher/`, or `frontend/src` uses these concepts.

## dataconnect/example/README.md

- `queries.gql:AddAssetToSandbox` lets any authenticated user insert an asset into any `sandboxId`; there is no ownership or collaborator check, unlike `CreateNewSandbox` and `GetUserSandboxes`, which bind to `auth.uid`.
- `queries.gql:CreateUserAccount` does not tie `User.id` to `auth.uid`, while `CreateNewSandbox` sets `ownerId_expr: "auth.uid"`.

## frontend/README.md

No drift detected.

## frontend/src/README.md

- `types.ts:ServerFrame` includes `system` event `sandbox_expired`. Nothing in `backend/`, `sandbox/`, or `dispatcher/` sends it, so the `sandbox_expired` branch in `hooks/useChatSocket.ts:handleFrame` is unreachable.

## frontend/src/auth/README.md

No drift detected.

## frontend/src/components/README.md

No drift detected.

## frontend/src/hooks/README.md

- Documents handling of `system`/`sandbox_expired`, which no server component produces. See `frontend/src/README.md`.

## infrastructure/README.md

- `Makefile:dev-cluster` creates `ostrich-llm` but never `redis-auth`, which both `redis-k8s.yaml` (`REDIS_PASSWORD`) and `gcp/sandbox-warmpool.yaml` (`REDIS_URL`) require, so Redis and the sandbox pods fail to start on a fresh cluster.
- `Makefile:dev-backend` sets `REDIS_URL="redis://localhost:6380"` with no password, while `redis-k8s.yaml` enforces `--requirepass`, so the local control plane cannot authenticate to Redis.

## infrastructure/aws/README.md

No drift detected.

## infrastructure/gcp/README.md

- Both `sandbox-network-policy.yaml:sandbox-egress-policy` and the new `sandbox-ingress-policy` select `app: sandbox`, but `sandbox-warmpool.yaml:podTemplate` sets no labels. Neither policy applies to warm pool pods, so the "only the dispatcher may reach the intake port" guarantee in `system_design/12_durable_delivery.md` is not enforced by these policies.
- `sandbox-warmpool.yaml` keeps the `TCP 443` egress rule its own comment marks as local-only, and injects `GEMINI_API_KEY`. It is the only warm pool definition, so there is no production variant that routes LLM traffic through `ai-gateway:4000`.
- The Workload Identity binding targets KSA `sandbox-chat/sandbox-agent-sa`, but no manifest creates that service account and the warm pool sets no `serviceAccountName`, so sandboxes never get the GCS identity Phase 5 describes; `sandbox/src/tools.py:save_workspace` then skips the upload.
- `dispatcher.yaml` hardcodes the GCP project ID in the service account annotation, image path, and `PROJECT_ID` env instead of deriving it from `var.project_id`.
- `istio-egress-policy.yaml` does not list the control plane's Cloud Run host (`TODO(prod)`), so in production sandbox reply callbacks fail and replies fall back to live-only delivery without being persisted.
- Phase 3 still describes Memorystore Redis as handling "Pub/Sub messaging between the Control Plane and the Sandbox pods"; since the durable delivery change it carries only streaming frames and cancel.

## sandbox/README.md

- `cli.py:run_cli` drives the graph with synchronous `agent.invoke`, but `src/tools.py:execute_python` is async-only, so every `execute_python` call fails in the CLI with `NotImplementedError`. `system_prompt.txt` tells the model to use `execute_python` for all Python.

## sandbox/src/README.md

- `tools.py:save_workspace` archives the hardcoded `/workspace` instead of `tools.py:_workspace_root()` (`WORKSPACE_DIR`), unlike `read_file` and `write_file`.
- `tools.py:save_workspace` zips the workspace before checking for GCS credentials, so local runs without credentials build and delete `/tmp/workspace.zip` on every call.
- `agent.py:_build_llm` defaults `LITELLM_API_KEY` to the hardcoded string `sk-internal-proxy-key`; the README lists the env var but not this default.
- `delivery.py:make_intake_app` dedupes `message_id` in an in-memory LRU, so a message redelivered after a pod restart runs again.
