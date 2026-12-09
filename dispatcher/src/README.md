# Dispatcher Source (`src`)

## Overview

The dispatcher process.
It subscribes to the `user-messages-dispatcher` Cloud Pub/Sub subscription, validates each queued user message, checks that the user owns an active sandbox session, mints a per-delivery reply token, and POSTs the message to the sandbox pod's `/deliver` endpoint.
Each message is acked or nacked based on the outcome, so undelivered messages are redelivered by Pub/Sub and eventually dead-lettered.

## Interface

- `dispatch.py:handle(data, attrs, *, is_active, sandbox_url_template, secret, token_ttl, timeout=10, post=requests.post) -> Decision` - pure decision function for one Pub/Sub message; returns `"ack"` or `"nack"`.
  Dependencies (`is_active`, `post`) are injected so it can be tested without Pub/Sub, a database, or a network.
- `dispatch.py:Decision` - `Literal["ack", "nack"]`.
- `dispatch.py:FORWARDED` - body fields copied to the sandbox payload: `message_id`, `sandbox_name`, `content`, `trace_context`, `callback_url` (`user_id` is deliberately not forwarded).
- `tokens.py:mint(secret, sandbox_name, message_id, ttl_seconds, now=None) -> str` - returns `"{exp}.{hex_hmac_sha256(secret, f'{sandbox_name}|{message_id}|{exp}')}"`.
- `main.py:main()` - process entry point (`uv run python -m src.main`).
  Environment variables:
  - `PROJECT_ID` (required).
  - `CALLBACK_SIGNING_SECRET` (required).
  - `DATABASE_URL` (required; `sqlite://<path>` selects SQLite, anything else is a Postgres DSN).
  - `PUBSUB_SUBSCRIPTION` (default `user-messages-dispatcher`).
  - `SANDBOX_URL_TEMPLATE` (default `http://{sandbox_name}.sandbox-chat.svc.cluster.local:8080/deliver`).
  - `TOKEN_TTL_SECONDS` (default `3600`).
  - `HEALTH_PORT` (default `8081`).
- `main.py:_session_checker(database_url)` - returns `is_active(user_id, sandbox_name) -> bool`, backed by `sqlite3` or a `psycopg_pool.ConnectionPool` (`min_size=1`, `max_size=4`).
- `main.py:_serve_health(port, alive)` - daemon-thread HTTP server; any `GET` returns 200 once `alive` is set, 503 before.
- `__init__.py` - empty package marker.

## Invariants

- `dispatch.py:handle` nacks (leaves for the dead-letter topic) when the body is not JSON or lacks `user_id`, `sandbox_name`, or `message_id`.
- `dispatch.py:handle` nacks when the Pub/Sub attributes `user_id`, `sandbox_name`, `message_id` do not exactly match the body; routing never trusts a mismatched message.
- `dispatch.py:handle` nacks when the session lookup raises, and acks (drops) when there is no active session for that user on that sandbox, because the message is already persisted in Postgres.
- `dispatch.py:handle` acks only when the sandbox answers exactly HTTP `202`; any other status or a `requests.RequestException` nacks.
- `tokens.py:mint` must stay byte-identical in output to `backend/src/controlplane/core/delivery_token.py:mint`, which verifies the token on the reply callback.
- Session check query (`main.py:_session_checker`): `SELECT 1 FROM sandbox_sessions WHERE user_id = ? AND sandbox_name = ? AND status = 'active'`.
- `main.py:main` bounds in-flight messages with `FlowControl(max_messages=20)`; per-sandbox ordering relies on Pub/Sub ordering keys set by the publisher.
- `TOKEN_TTL_SECONDS` must outlive the longest agent turn plus reply retries (comment in `main.py:main`).

## Side Effects

- Pub/Sub: streaming pull on the configured subscription; `message.ack()` / `message.nack()` per `handle` decision (`main.py:main.callback`).
- Database: read-only `SELECT` against `sandbox_sessions` (Postgres pool or SQLite file) per message.
- Network: HTTP `POST` with a JSON payload (forwarded fields plus `callback_token`) to `SANDBOX_URL_TEMPLATE` formatted with `sandbox_name`, 10 second timeout (`dispatch.py:handle`).
- Opens an HTTP health listener on `0.0.0.0:HEALTH_PORT` (`main.py:_serve_health`).
- Configures root logging to stdout at INFO on import (`main.py`).

## Verification

- Run: `cd dispatcher && uv run pytest`
