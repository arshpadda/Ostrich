# Ostrich dispatcher

Consumes the `user-messages` Cloud Pub/Sub subscription and delivers each message to the user's sandbox.
For every message it checks that the user owns an active sandbox session for the target sandbox, mints a short-lived reply token, and POSTs the message to the pod's `/deliver` endpoint.
It acks only when the sandbox answers `202 Accepted`, so anything undelivered is retried by Pub/Sub and eventually dead-lettered.
See `system_design/12_durable_delivery.md`.

Run locally: `uv run python -m src.main` (set `PROJECT_ID`, `PUBSUB_EMULATOR_HOST`, `DATABASE_URL`, `CALLBACK_SIGNING_SECRET`, `SANDBOX_URL_TEMPLATE`).

## Overview

Standalone Python service (`pyproject.toml`: `ostrich-dispatcher`) deployed via `infrastructure/gcp/dispatcher.yaml`.
It sits between the control plane, which publishes user messages to the `user-messages` topic, and the sandbox pods, which accept them on `POST /deliver` (`sandbox/src/delivery.py`).

## Subdirectories & Boundaries

- src: [./src/README.md](./src/README.md) - the dispatcher process: `src/main.py:main` (Pub/Sub subscriber, session checker, health server), `src/dispatch.py:handle` (ack/nack decision per message), `src/tokens.py:mint` (per-delivery reply token, must match `backend/src/controlplane/core/delivery_token.py`).
- scripts: [./scripts/README.md](./scripts/README.md) - `init_emulator.py` creates the `user-messages` topic, `user-messages-dlq` dead-letter topic, and `user-messages-dispatcher` subscription on the local Pub/Sub emulator.

## Invariants

- A message is acked only when delivered (sandbox `202`) or when the user has no active session on that sandbox (`src/dispatch.py:handle`); every other failure nacks for redelivery and eventual dead-lettering (`max_delivery_attempts=10`).
- Pub/Sub attributes and body must agree on `user_id`, `sandbox_name`, `message_id`, or the message is nacked.
- Reply tokens are bound to `(sandbox_name, message_id)` and expire after `TOKEN_TTL_SECONDS` (default 3600).

## Side Effects

- Consumes and acks/nacks Pub/Sub messages, reads `sandbox_sessions` from Postgres (or SQLite locally), POSTs to sandbox pods, and serves a health endpoint on `HEALTH_PORT` (default 8081).

## Verification

- Run: `cd dispatcher && uv run pytest`
