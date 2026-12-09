# ruff: noqa: E501  (auto-generated migration; long SQL lines are expected)
from tortoise import BaseDBAsyncClient

RUN_IN_TRANSACTION = True


async def upgrade(db: BaseDBAsyncClient) -> str:
    return """
        CREATE TABLE IF NOT EXISTS "outbox_messages" (
    "id" UUID NOT NULL PRIMARY KEY,
    "sandbox_name" VARCHAR(255) NOT NULL,
    "user_id" UUID NOT NULL,
    "body" JSONB NOT NULL,
    "attempts" INT NOT NULL DEFAULT 0,
    "last_error" TEXT,
    "created_at" TIMESTAMPTZ NOT NULL DEFAULT CURRENT_TIMESTAMP,
    "message_id" UUID NOT NULL UNIQUE REFERENCES "chat_messages" ("id") ON DELETE CASCADE
);
CREATE INDEX IF NOT EXISTS "idx_outbox_mess_created_d5ea47" ON "outbox_messages" ("created_at");
COMMENT ON TABLE "outbox_messages" IS 'A user message committed but not yet published to Pub/Sub (transactional outbox).';"""


async def downgrade(db: BaseDBAsyncClient) -> str:
    return """
        DROP TABLE IF EXISTS "outbox_messages";"""


MODELS_STATE = (
    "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"
)
