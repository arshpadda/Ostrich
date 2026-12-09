# controlplane.core

## Overview
Shared infrastructure for the control plane: settings, Tortoise ORM config, Firebase authentication, the HMAC delivery token used by the sandbox reply callback, and structured logging with OpenTelemetry.
Every other control plane package imports from here.

## Interface
- `config.py:Settings` - `pydantic_settings.BaseSettings` with fields `DATABASE_URL`, `REDIS_URL`, `GEMINI_API_KEY`, `GENERATE_SCHEMAS`, `SANDBOX_NAMESPACE`, `SANDBOX_WARMPOOL`, `SANDBOX_KUBE_CONTEXT`, `SANDBOX_CLAIM_TIMEOUT_SECONDS`, `SANDBOX_KUBE_REQUEST_TIMEOUT_SECONDS`, and the durable-delivery fields `PROJECT_ID` (default `""`), `PUBSUB_TOPIC` (default `"user-messages"`), `CONTROLPLANE_PUBLIC_URL` (default `"http://localhost:8001"`), `CALLBACK_SIGNING_SECRET` (default `""`).
- `config.py:settings` - module-level `Settings()` instance.
- `config.py:TORTOISE_ORM` - Tortoise config with one `default` connection and app `models` loading `src.controlplane.database.models` and `aerich.models`.
- `delivery_token.py:mint(secret, sandbox_name, message_id, ttl_seconds, now=None) -> str` - returns `"<exp>.<hex HMAC-SHA256 of 'sandbox_name|message_id|exp'>"`.
- `delivery_token.py:verify(secret, token, sandbox_name, message_id, now=None) -> bool` - checks format, expiry, and signature.
- `auth.py:security` - `HTTPBearer()` scheme.
- `auth.py:get_current_user(credentials) -> dict` - async FastAPI dependency that verifies a Firebase ID token and returns the decoded token.
- `auth.py:init_firebase()` - initializes the Firebase Admin SDK once.
- `logging_config.py:request_id_context`, `logging_config.py:user_id_context` - `ContextVar`s holding request-scoped metadata.
- `logging_config.py:RequestContextFilter` - `logging.Filter` that copies those context vars onto each record as `request_id` and `user_id`.
- `logging_config.py:setup_logging()` - configures the root logger and returns it.
- `logging_config.py:logging_middleware(request, call_next)` - HTTP middleware that sets a fresh `request_id` per request.

## Invariants
- `config.py:Settings.model_config` reads `../.env` (relative to the process working directory) and ignores unknown keys.
- `config.py` builds an explicit asyncpg credentials dict only when `DATABASE_URL` has a `host` query parameter (for example a Cloud SQL socket path); otherwise the URL string is used as is.
- `config.py:Settings.CALLBACK_SIGNING_SECRET` is shared with the dispatcher only, never with the sandbox (comment in `config.py:Settings`).
- `delivery_token.py:verify` fails closed: it returns `False` when `secret` is empty, the token is malformed, or `exp` is in the past, and compares signatures with `hmac.compare_digest`.
- `delivery_token.py:mint` must stay byte-identical to the dispatcher's copy in `dispatcher/src/tokens.py`; the shared test vector in `backend/tests/test_delivery_token.py` keeps them in sync.
- `config.py:Settings.GENERATE_SCHEMAS` defaults to `False` so Aerich migrations own the schema; tests set it to `True`.
- `auth.py:get_current_user` runs the blocking `firebase_admin.auth.verify_id_token` in `asyncio.to_thread`, and it stays `async def` so `user_id_context.set` reaches the request context.
- `auth.py:get_current_user` raises `HTTPException(401, "Invalid or expired token.")` with `WWW-Authenticate: Bearer` on any verification failure.
- `auth.py:init_firebase` is a no-op if `firebase_admin._apps` is non-empty, and it requires the `PROJECT_ID` environment variable (`os.environ["PROJECT_ID"]` raises `KeyError` if unset); it reads the raw environment, not `config.py:Settings.PROJECT_ID`, so a value only in `../.env` does not reach it.
- `logging_config.py:setup_logging` renames `levelname` to `severity` and `asctime` to `timestamp` for GCP Cloud Logging, and sets the root level to `INFO`.
- `logging_config.py:setup_logging` attaches OTLP log and trace exporters only when `OTEL_EXPORTER_OTLP_ENDPOINT` is set.
- `logging_config.py:logging_middleware` resets both context vars in `finally`.

## Side Effects
- `logging_config.py:setup_logging` removes all existing root logger handlers, adds a JSON stdout handler, and sets the global OpenTelemetry logger and tracer providers (service name `ostrich-controlplane`).
- When `OTEL_EXPORTER_OTLP_ENDPOINT` is set, `logging_config.py:setup_logging` sends logs and spans over insecure gRPC OTLP to that endpoint.
- `auth.py:get_current_user` calls Firebase (`auth.verify_id_token`) and logs a warning with the traceback on failure.
- `auth.py:init_firebase` initializes a process-global Firebase app with Application Default Credentials.
- Importing `config.py` reads the environment and `../.env`.

## Verification
- Run: `cd backend && uv run pytest tests`
