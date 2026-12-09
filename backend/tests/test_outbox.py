"""The outbox relay: publishes committed messages, keeps failures, and keeps per-sandbox order."""

import asyncio
import os
from types import SimpleNamespace
from unittest.mock import patch

from tortoise import Tortoise

from src.controlplane.database.models import ChatMessage, OutboxMessage, User
from src.controlplane.services import outbox


class FakePublisher:
    """Records publishes; raises for any message id listed in fail_ids."""

    def __init__(self, fail_ids=()):
        self.fail_ids = set(fail_ids)
        self.published = []

    async def __call__(self, app, *, sandbox_name, user_id, message_id, body):
        if message_id in self.fail_ids:
            raise RuntimeError("pubsub down")
        self.published.append(message_id)
        return "server-id"


def _app():
    return SimpleNamespace(state=SimpleNamespace(outbox_wakeup=asyncio.Event()))


async def _enqueue(user, sandbox_name, content):
    msg = await ChatMessage.create(user=user, content=content)
    await OutboxMessage.create(
        message=msg, sandbox_name=sandbox_name, user_id=user.id, body={"message_id": str(msg.id), "content": content}
    )
    return str(msg.id)


async def _drain(publisher):
    with patch.object(outbox, "publish_user_message", publisher):
        return await outbox.drain(_app())


# SQLite by default; point this at a scratch Postgres database to exercise the
# advisory-lock path as well (the schema is created from the models).
DB_URL = os.environ.get("OUTBOX_TEST_DATABASE_URL", "sqlite://:memory:")


async def _with_db(scenario):
    await Tortoise.init(db_url=DB_URL, modules={"models": ["src.controlplane.database.models"]})
    try:
        await Tortoise.generate_schemas(safe=True)
        await OutboxMessage.all().delete()
        await scenario()
    finally:
        await Tortoise.close_connections()


def test_relay_publishes_in_order_retries_failures_and_holds_back_the_rest_of_that_sandbox():
    async def scenario():
        user = await User.create(email=f"outbox-{os.urandom(4).hex()}@example.com")
        a1 = await _enqueue(user, "sb-a", "a1")
        a2 = await _enqueue(user, "sb-a", "a2")
        b1 = await _enqueue(user, "sb-b", "b1")

        # Pub/Sub rejects a1: a2 must wait behind it, the other sandbox is unaffected.
        down = FakePublisher(fail_ids={a1})
        assert await _drain(down) is False
        assert down.published == [b1]
        left = await OutboxMessage.all().order_by("created_at")
        assert [str(r.message_id) for r in left] == [a1, a2]
        assert left[0].attempts == 1 and "pubsub down" in left[0].last_error
        assert left[1].attempts == 0

        # Pub/Sub recovers: both go out, in send order, and the outbox empties.
        up = FakePublisher()
        assert await _drain(up) is True
        assert up.published == [a1, a2]
        assert await OutboxMessage.all().count() == 0
        # The chat history itself is untouched.
        assert await ChatMessage.filter(user=user).count() == 3

    asyncio.run(_with_db(scenario))
