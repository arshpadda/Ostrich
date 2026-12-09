# controlplane

## Overview
The Ostrich control plane: a FastAPI application that authenticates users with Firebase, stores profiles and chat history in Postgres through Tortoise ORM, claims a per-user Kubernetes sandbox, and bridges WebSocket chat to that sandbox.
User messages go out through Cloud Pub/Sub to a dispatcher that delivers them to the sandbox; the final reply returns through the token-authenticated `POST /internal/sandbox/reply` callback; Redis carries only live `token`/`tool_call`/final frames and `cancel`.
`server.py` builds the app and wires the subpackages together.

## Interface
- `server.py:app` - the `FastAPI` instance (title `Ostrich Chatbot API`), served by `src/main.py:start` as `src.controlplane.server:app`.
- `server.py:lifespan(app)` - startup and shutdown hook.
- `GET /livez` (`server.py:livez`) - liveness, no I/O, returns `{"status": "alive"}`.
- `GET /readyz` (`server.py:readyz`) - readiness, checks the database (`SELECT 1`) and Redis (`PING`), returns 503 with per-check errors if either fails.
- `GET /health` (`server.py:health_check`) - back-compat alias returning `{"status": "healthy"}`.
- Prometheus metrics exposed by `prometheus_fastapi_instrumentator.Instrumentator().instrument(app).expose(app)` (library default path `/metrics`).
- Routers mounted from `routers.users`, `routers.chat`, `routers.sandbox_callback`, and `routers.ws`.
- Subpackages:
  - [core](./core/README.md) - settings, ORM config, Firebase auth, delivery token, logging.
  - [database](./database/README.md) - Tortoise models and Pydantic schemas.
  - [routers](./routers/README.md) - `/users`, `/chat`, `/ws/chat`, and `/internal/sandbox/reply`.
  - [services](./services/README.md) - Kubernetes `SandboxClaim` lifecycle and Pub/Sub publishing.

## Invariants
- `server.py:lifespan` owns process-wide resources (the Pub/Sub publisher is the exception: `services.publisher._get_client` creates it lazily on `app.state.pubsub_publisher`): it calls `init_firebase()` and creates `app.state.redis_pool` on startup, and disconnects the pool on shutdown; routers must use `app.state.redis_pool` rather than their own connections.
- `/livez` must stay free of I/O so dependency outages do not restart the pod; dependency checks belong in `/readyz` (`server.py:livez`, `server.py:readyz` docstrings).
- CORS allows only `http://localhost:5173`, `https://ostr-499118.web.app`, and `https://ostr-499118.firebaseapp.com`, with credentials (`server.py` `CORSMiddleware`).
- `register_tortoise` uses `core.config.TORTOISE_ORM` with `generate_schemas=settings.GENERATE_SCHEMAS` and `add_exception_handlers=True`.
- `server.py` calls `setup_logging()` at import time, before the app is created.

## Side Effects
- Import of `server.py` reconfigures root logging and global OpenTelemetry providers (`core.logging_config.setup_logging`), and imports `services.orchestrator` (through `routers.ws`), which loads Kubernetes config.
- Startup initializes Firebase and a Redis connection pool from `settings.REDIS_URL` with `health_check_interval=30` (`server.py:lifespan`).
- `register_tortoise` opens and closes the database connection with the app lifecycle.
- `FastAPIInstrumentor.instrument_app(app)` emits OpenTelemetry spans for each request.
- `/readyz` queries the database and pings Redis on every call.

## Verification
- Run: `cd backend && uv run pytest tests`
