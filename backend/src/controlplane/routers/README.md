# controlplane.routers

## Overview
FastAPI routers for the control plane: REST user profiles, REST chat history, the WebSocket chat bridge to a per-user sandbox, and the internal sandbox reply callback.
User messages are committed together with an outbox row (`ws.py`), and the outbox relay (`services/outbox.py`) publishes them to Cloud Pub/Sub; a separate dispatcher delivers them to the sandbox.
The sandbox's final reply comes back through `POST /internal/sandbox/reply` (`sandbox_callback.py`), which persists it and pushes it live over Redis.
Redis is used only for live `token`/`tool_call`/final `message` frames and for `cancel`.
`../server.py` mounts all four routers.

## Interface
- `users.py:router` (prefix `/users`, tag `Users`), all routes require `core.auth.get_current_user`:
  - `POST /users/` (`create_user`) - creates the profile for the caller's Firebase identity, returns `UserRead`, status 201.
  - `GET /users/me` (`get_current_user_profile`) - returns the caller's profile.
  - `GET /users/{user_id}` (`get_user`), `PUT /users/{user_id}` (`update_user`), `DELETE /users/{user_id}` (`delete_user`, status 204).
- `chat.py:router` (prefix `/chat`, tag `Chat`), all routes require `core.auth.get_current_user`:
  - `GET /chat/` (`list_messages`) - caller's messages ordered by `created_at`, with `limit` (default 50, 1 to 200) and `offset` (default 0).
  - `POST /chat/` (`create_message`) - stores a user message from `ChatMessageCreate`, status 201.
- `ws.py:router` (prefix `/ws`, tag `WebSocket`):
  - `WebSocket /ws/chat?token=<firebase id token>` (`websocket_endpoint`).
  - `ws.py:verify_ws_token(token)` - returns the decoded Firebase token or `None`.
- `sandbox_callback.py:router` (prefix `/internal/sandbox`, tag `Internal`), no Firebase auth; authenticated by a per-delivery HMAC token:
  - `POST /internal/sandbox/reply` (`sandbox_reply`) - body `SandboxReply`; returns `{"status": "ok"}`, or `{"status": "duplicate"}` on a retried callback; 401 on a bad token, 404 on an unknown message or sandbox mismatch.
  - `sandbox_callback.py:SandboxReply` - Pydantic body with `message_id: UUID`, `sandbox_name: str`, `stream_message_id: str`, `content: str`, `token: str`.

WebSocket frames (`ws.py:websocket_endpoint`):
- Server to client: `{"type": "system", "event": "sandbox_provisioning"}`, `{"type": "system", "event": "connected"}`, `{"type": "error", "message": ...}` (including `"Could not send your message. Please retry."` when saving the message fails), and every non-`cancel` frame received on the Redis channel, forwarded unchanged.
- Client to server: `{"type": "cancel"}`, `{"type": "user_message", "content": ...}`, or raw text (treated as message content).
- Server to Pub/Sub (`ws.py:websocket_endpoint` stores it as `OutboxMessage.body`; `services/outbox.py` publishes it): `{"message_id", "user_id", "sandbox_name", "content", "trace_context", "callback_url": "<CONTROLPLANE_PUBLIC_URL>/internal/sandbox/reply"}`.
- Server to sandbox (Redis publish on `channel:sandbox:{sandbox_name}`): `{"type": "cancel"}` only.
- Callback to client (Redis publish by `sandbox_callback.py:sandbox_reply`): `{"type": "message", "message_id": <stream_message_id>, "role": "bot", "content", "done": true}`.

## Invariants
- `users.py:create_user` returns 400 if a `User` already exists for the token `uid`, stores `firebase_uid` from the token, and overrides `email` with the token's email when present.
- `users.py:get_user`, `update_user`, and `delete_user` return 404 for an unknown id and 403 when `user_obj.firebase_uid` differs from the token `uid`.
- `chat.py:list_messages` and `create_message` return 404 when the caller has no `User` row.
- `chat.py:create_message` only stores the row; it writes no outbox row, so a message posted there never reaches a sandbox (only `ws.py:websocket_endpoint` enqueues).
- `ws.py:websocket_endpoint` accepts the socket first, then closes with code 1008 on a bad token or missing profile, and with code 1011 when `claim_sandbox` returns `None`.
- `ws.py:websocket_endpoint` uses claim name `claim-{user_obj.id}` and Redis channel `channel:sandbox:{sandbox_name}`.
- Before creating a new `SandboxSession`, `ws.py:websocket_endpoint` marks all of the user's `active` sessions as `released` (one logical sandbox per user).
- `ws.py:listen_to_redis` persists nothing; it forwards every Redis frame except `cancel` frames (which `ws.py` publishes itself on the same channel).
- Bot replies are persisted only by `sandbox_callback.py:sandbox_reply`, before the live Redis push, so a reply survives the user being offline.
- `ws.py:websocket_endpoint` saves the user `ChatMessage` and its `OutboxMessage` in one transaction, then sets `app.state.outbox_wakeup`; it never publishes itself, so once the transaction commits, delivery to Pub/Sub no longer depends on this process or on Pub/Sub being up.
- If that transaction raises, nothing is saved and the client gets an error frame instead of the socket closing, so a resend cannot duplicate the message.
- Cancel frames are relayed to Redis and never persisted.
- `sandbox_callback.py:sandbox_reply` checks, in order: `core.delivery_token.verify(settings.CALLBACK_SIGNING_SECRET, token, sandbox_name, message_id)` (401), then that `message_id` is a non-bot `ChatMessage` whose `SandboxSession.sandbox_name` equals the body's `sandbox_name` (404).
- `sandbox_callback.py:sandbox_reply` is idempotent: a duplicate `in_reply_to` raises `IntegrityError`, which returns `{"status": "duplicate"}` without re-pushing the frame.
- `sandbox_callback.py:sandbox_reply` treats the Redis push as best-effort: a `RedisError` is logged and the call still returns `{"status": "ok"}`.
- The `finally` block in `ws.py:websocket_endpoint` always cancels the Redis listener, unsubscribes, marks the session `released`, and calls `release_sandbox`.
- `ws.py:listen_to_redis` retries Redis read errors after a 1 second sleep instead of exiting.

## Side Effects
- Database writes: `User` create/update/delete (`users.py`), user `ChatMessage` create (`chat.py:create_message`, `ws.py:websocket_endpoint`), `OutboxMessage` create in the same transaction (`ws.py:websocket_endpoint`), bot `ChatMessage` create with `in_reply_to` (`sandbox_callback.py:sandbox_reply`), `SandboxSession` create and status updates (`ws.py:websocket_endpoint`).
- Firebase token verification via `asyncio.to_thread(auth.verify_id_token, ...)` (`ws.py:verify_ws_token`).
- Kubernetes calls through `services.orchestrator.claim_sandbox` and `release_sandbox`, run in a thread (`ws.py:websocket_endpoint`).
- Sets `app.state.outbox_wakeup` after each committed user message, so the outbox relay publishes it at once (`ws.py:websocket_endpoint`).
- Redis subscribe and `cancel` publish on `channel:sandbox:<name>` using the shared pool `websocket.app.state.redis_pool` (`ws.py:websocket_endpoint`).
- Redis publish of the final bot frame on `channel:sandbox:<name>` using `request.app.state.redis_pool` (`sandbox_callback.py:sandbox_reply`).
- Injects the current OpenTelemetry trace context into each enqueued user message (`ws.py:websocket_endpoint`, `opentelemetry.propagate.inject`).

## Verification
- Run: `cd backend && uv run pytest tests`
