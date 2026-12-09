# migrations

## Overview
Root folder of the Aerich migration history, set by `[tool.aerich] location = "./migrations"` in `backend/pyproject.toml`.
It holds no source files of its own, only the per-app migration folder.

## Subdirectories & Boundaries
- models: [./models/README.md](./models/README.md) - Ordered Aerich `upgrade`/`downgrade` scripts that create and change the `users`, `chat_messages` (including the `in_reply_to` idempotency column), `sandbox_sessions`, `outbox_messages`, and `aerich` tables.
