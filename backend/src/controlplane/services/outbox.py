"""Relay the transactional outbox to Cloud Pub/Sub.

routers/ws.py commits each user message together with an OutboxMessage row, so a
committed message is never lost to a Pub/Sub outage or a crash before publish.
This relay is the only publisher: it drains pending rows oldest first, publishes
each one, and deletes it once Pub/Sub acks. Delivery is at-least-once (a crash
between the ack and the delete republishes the row); downstream is idempotent
(ChatMessage.in_reply_to is unique, and the dispatcher drops stale sessions).
"""

import asyncio
import logging

from fastapi import FastAPI
from tortoise.transactions import in_transaction

from ..database.models import OutboxMessage
from .publisher import publish_user_message

logger = logging.getLogger(__name__)

POLL_SECONDS = 2.0  # fallback for rows written by other replicas and for retries
BATCH_SIZE = 100
MAX_BACKOFF_SECONDS = 30.0
# Arbitrary constant key for the Postgres advisory lock that elects one draining replica.
_ADVISORY_LOCK_KEY = 0x0575_7262_6F78  # "outbox"


async def drain(app: FastAPI) -> bool:
    """Publish one batch of pending rows. Returns True if every publish succeeded.

    Within a sandbox, rows go out in created_at order; after a failure the rest of
    that sandbox's rows wait for the next drain so the order is kept.
    """
    async with in_transaction() as conn:
        # One replica drains at a time, which keeps per-sandbox order across
        # replicas. The lock is released when this transaction ends.
        if conn.capabilities.dialect == "postgres":
            _, rows = await conn.execute_query("SELECT pg_try_advisory_xact_lock($1) AS locked", [_ADVISORY_LOCK_KEY])
            if not rows[0]["locked"]:
                return True

        pending = await OutboxMessage.all().using_db(conn).order_by("created_at").limit(BATCH_SIZE)
        failed_sandboxes: set[str] = set()
        for row in pending:
            if row.sandbox_name in failed_sandboxes:
                continue
            try:
                await publish_user_message(
                    app,
                    sandbox_name=row.sandbox_name,
                    user_id=str(row.user_id),
                    message_id=str(row.message_id),
                    body=row.body,
                )
            except Exception as e:
                failed_sandboxes.add(row.sandbox_name)
                logger.warning("Outbox publish failed for %s (attempt %d): %s", row.message_id, row.attempts + 1, e)
                row.attempts += 1
                row.last_error = repr(e)[:2000]
                await row.save(using_db=conn, update_fields=["attempts", "last_error"])
                continue
            await row.delete(using_db=conn)
    if len(pending) == BATCH_SIZE and not failed_sandboxes:
        app.state.outbox_wakeup.set()  # more rows may be waiting: drain again at once
    return not failed_sandboxes


async def run_relay(app: FastAPI) -> None:
    """Drain on every wakeup (set by routers/ws.py) or when the idle timer fires.

    The timer is POLL_SECONDS, stretched by exponential backoff while publishes
    fail. A wakeup always drains at once, so new messages are never held back by
    a failing one.
    """
    wakeup: asyncio.Event = app.state.outbox_wakeup
    backoff = 0.0
    while True:
        try:
            await asyncio.wait_for(wakeup.wait(), timeout=backoff or POLL_SECONDS)
        except TimeoutError:
            pass
        wakeup.clear()
        try:
            ok = await drain(app)
        except Exception:
            logger.error("Outbox drain failed", exc_info=True)
            ok = False
        backoff = 0.0 if ok else min(max(backoff * 2, 1.0), MAX_BACKOFF_SECONDS)
