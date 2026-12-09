# Dispatcher Scripts (`scripts`)

## Overview

Local development helpers for the dispatcher.
`init_emulator.py` creates the Pub/Sub topics and subscription on the local Pub/Sub emulator, mirroring the resources in `infrastructure/gcp/main.tf`.

## Interface

- `init_emulator.py` - top-level script (no functions); run with `PUBSUB_EMULATOR_HOST` and `PROJECT_ID` set, for example `uv run python scripts/init_emulator.py` from `dispatcher/`.
  Prints `emulator ready: <subscription path>` on success.

## Invariants

- Resource names are fixed: topic `user-messages`, dead-letter topic `user-messages-dlq`, subscription `user-messages-dispatcher` (`init_emulator.py`).
- Subscription settings: `enable_message_ordering=True`, `ack_deadline_seconds=30`, `dead_letter_policy` to `user-messages-dlq` with `max_delivery_attempts=10` (`init_emulator.py`).
  Keep these in sync with `infrastructure/gcp/main.tf:google_pubsub_subscription.user_messages_dispatcher`.
- Idempotent: `AlreadyExists` is swallowed for every create, so re-running is safe; existing resources are not updated.
- `PROJECT_ID` is required (`os.environ["PROJECT_ID"]`).

## Side Effects

- Creates Pub/Sub topics and a subscription via `pubsub_v1.PublisherClient.create_topic` and `pubsub_v1.SubscriberClient.create_subscription`.
  Without `PUBSUB_EMULATOR_HOST` set, the client libraries target real GCP for `PROJECT_ID`.

## Verification

- Run: `cd dispatcher && uv run pytest`
