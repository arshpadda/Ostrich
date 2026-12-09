# controlplane.services

## Overview
Sandbox lifecycle management through the kubernetes-sigs agent-sandbox controller, plus publishing user messages to the durable Cloud Pub/Sub inbound topic through a transactional outbox.
The control plane claims a pre-warmed sandbox from a `SandboxWarmPool` by creating a `SandboxClaim` custom resource, and reads back the sandbox name, which is the in-pod worker's Redis channel key (`orchestrator.py` module docstring) and the Pub/Sub ordering key (`publisher.py:publish_user_message`).
A separate dispatcher (outside `backend/`) consumes the topic and delivers each message to the sandbox (`publisher.py` module docstring).

## Interface
- `orchestrator.py:claim_sandbox(user_id: uuid.UUID) -> str | None` - creates or reuses the user's `SandboxClaim` and returns the resolved sandbox name, or `None` on failure or timeout.
- `orchestrator.py:release_sandbox(user_id: uuid.UUID) -> None` - deletes the user's `SandboxClaim`.
- `publisher.py:publish_user_message(app, *, sandbox_name, user_id, message_id, body) -> str` - async; publishes `json.dumps(body)` to `settings.PUBSUB_TOPIC` in project `settings.PROJECT_ID` with `ordering_key=sandbox_name` and attributes `user_id`, `sandbox_name`, `message_id`; returns the server-assigned message id after the ack, raises on failure.
- `outbox.py:run_relay(app) -> None` - async, runs forever (started and cancelled by `../server.py` lifespan); drains on every `app.state.outbox_wakeup` set, else every `POLL_SECONDS` (2), stretched by exponential backoff up to `MAX_BACKOFF_SECONDS` (30) while publishes fail.
- `outbox.py:drain(app) -> bool` - publishes up to `BATCH_SIZE` (100) pending `OutboxMessage` rows oldest first through `publish_user_message`, deletes each on ack, records `attempts`/`last_error` on failure; returns `True` when nothing failed.
- `orchestrator.py:GROUP` (`extensions.agents.x-k8s.io`), `orchestrator.py:VERSION` (`v1beta1`), `orchestrator.py:CLAIM_PLURAL` (`sandboxclaims`).

## Invariants
- The claim name is always `claim-{user_id}` (`orchestrator.py:_claim_name`), so reconnects reuse the same claim; a 409 on create is treated as "already claimed" and is not an error.
- The claim spec references `settings.SANDBOX_WARMPOOL` and sets `lifecycle.shutdownPolicy: Delete`, so deleting the claim tears down the sandbox.
- Every Kubernetes call passes `_request_timeout=settings.SANDBOX_KUBE_REQUEST_TIMEOUT_SECONDS`.
- `claim_sandbox` polls every 0.5 seconds until `status.sandbox.name` is set or `settings.SANDBOX_CLAIM_TIMEOUT_SECONDS` elapses; read errors during polling are logged and retried.
- `release_sandbox` ignores 404 and never raises; other errors are only logged.
- `publisher.py:_get_client` creates the `pubsub_v1.PublisherClient` lazily on first publish (with `enable_message_ordering=True`) and caches it on `app.state.pubsub_publisher`, so importing the app needs no GCP credentials.
- On a failed publish, `publisher.py:publish_user_message` calls `client.resume_publish(topic_path, sandbox_name)` before re-raising, because a failure pauses that ordering key.
- `outbox.py` is the only caller of `publish_user_message`; `routers/ws.py` only writes outbox rows.
- Delivery to Pub/Sub is at-least-once: a crash after the ack but before the row delete republishes it (`outbox.py` module docstring).
- Within one sandbox, rows are published in `created_at` order: after a failure, that sandbox's later rows wait for the next drain (`outbox.py:drain`).
- On Postgres, `drain` runs inside a transaction holding `pg_try_advisory_xact_lock(_ADVISORY_LOCK_KEY)`, so only one replica drains at a time; a replica that does not get the lock returns at once. SQLite (local dev, tests) skips the lock.
- Both `orchestrator.py` functions are blocking (`time.sleep`, synchronous client) and must be called off the event loop, as `routers/ws.py` does with `asyncio.to_thread`.

## Side Effects
- Import time: `orchestrator.py:_load_kube_config()` loads in-cluster config, else the kubeconfig context `settings.SANDBOX_KUBE_CONTEXT` (or the current context), and logs a warning if neither works.
- `claim_sandbox` creates and reads `SandboxClaim` objects in namespace `settings.SANDBOX_NAMESPACE`.
- `release_sandbox` deletes the `SandboxClaim` in that namespace.
- `outbox.py:drain` reads, updates and deletes `outbox_messages` rows.
- `publisher.py:publish_user_message` makes a network publish to Cloud Pub/Sub (or `PUBSUB_EMULATOR_HOST`, honoured by the client library per `core/config.py` comment) and sets `app.state.pubsub_publisher`.

## Verification
- Run: `cd backend && uv run pytest tests`
