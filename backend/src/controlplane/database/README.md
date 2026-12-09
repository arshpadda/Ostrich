# controlplane.database

## Overview
Tortoise ORM models and the Pydantic schemas derived from them.
The schema they describe is created in production by the Aerich migrations in [../../../migrations/models/README.md](../../../migrations/models/README.md).

## Interface
- `models.py:User` - table `users`: `id` (UUID PK), `firebase_uid` (unique, nullable, indexed), `email` (unique, indexed), `first_name`, `last_name`, `created_at`, `updated_at`.
- `models.py:SandboxSession` - table `sandbox_sessions`: `id`, `user` (FK `User`, `related_name="sandbox_sessions"`), `claim_name`, `sandbox_name` (nullable), `status` (default `"active"`), `error` (nullable), `created_at`, `released_at` (nullable); ordered by `-created_at`.
- `models.py:ChatMessage` - table `chat_messages`: `id`, `user` (FK `User`, `related_name="messages"`), `sandbox_session` (FK `SandboxSession`, nullable, `on_delete=SET_NULL`), `content`, `is_bot` (default `False`), `in_reply_to` (UUID, nullable, unique), `created_at`; ordered by `created_at`; composite index `(user_id, created_at)`.
- `models.py:OutboxMessage` - table `outbox_messages`: `id`, `message` (one-to-one `ChatMessage`, `related_name="outbox"`, `on_delete=CASCADE`), `sandbox_name` (Pub/Sub ordering key), `user_id` (UUID), `body` (JSON, the exact Pub/Sub payload), `attempts` (default 0), `last_error` (nullable), `created_at` (indexed); ordered by `created_at`.
- `schemas.py:UserCreate` - Pydantic model of `User` excluding read-only fields and `firebase_uid`.
- `schemas.py:UserRead` - full Pydantic model of `User`.
- `schemas.py:UserUpdate` - Pydantic model of `User` excluding read-only fields, `firebase_uid`, and `email`.
- `schemas.py:ChatMessageRead` - Pydantic model of `ChatMessage`.
- `schemas.py:ChatMessageCreate` - request body with one field, `content: str`.

## Invariants
- Clients can never set `firebase_uid` through `UserCreate` or `UserUpdate`, and cannot change `email` through `UserUpdate` (`schemas.py` `exclude=` lists).
- `SandboxSession.status` takes the values `active`, `released`, or `failed` (comment on `models.py:SandboxSession.status`; not enforced by a DB constraint).
- `SandboxSession` is the only lasting record of which sandbox served a session, because the Kubernetes `SandboxClaim` is deleted on disconnect (`models.py:SandboxSession` docstring).
- `ChatMessage.sandbox_session` is nullable for legacy rows and is set to `NULL` if its session is deleted (`models.py:ChatMessage.sandbox_session`).
- `ChatMessage.in_reply_to` holds, on a bot reply, the id of the user message it answers; its `unique=True` makes a retried sandbox callback unable to persist the same reply twice (`models.py:ChatMessage.in_reply_to`).
- An `OutboxMessage` row exists only while its message is not yet published: `routers/ws.py` creates it in the same transaction as the `ChatMessage`, and `services/outbox.py` deletes it once Pub/Sub acks (`models.py:OutboxMessage` docstring).
- Model changes require a matching Aerich migration in `backend/migrations/models`.

## Side Effects
- None at import time; the models read and write the Tortoise `default` connection only when called by routers.

## Verification
- Run: `cd backend && uv run pytest tests`
