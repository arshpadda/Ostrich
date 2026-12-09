# Data Connect Schema

## Overview
Firebase Data Connect GraphQL schema for the `ostrich` service.
Each `@table` type maps to a PostgreSQL table in the Cloud SQL datasource declared in [../dataconnect.yaml](../dataconnect.yaml).
Data Connect derives the insert/query operations (for example `user_insert`, `sandboxes`) used by connectors from these types.

## Interface
- `schema.gql:User` - `@table` with `username: String!`, `email: String!`, `avatarUrl: String`, `bio: String`.
- `schema.gql:Sandbox` - `@table` with `owner: User!`, `title: String!`, `createdAt: Timestamp!`, `description`, `themeColor`, `isPublic: Boolean`, `isArchived: Boolean`.
- `schema.gql:Asset` - `@table` with `sandbox: Sandbox!`, `type: String!`, `positionX: Float!`, `positionY: Float!`, `content`, `label`.
- `schema.gql:Collaborator` - `@table(key: ["user", "sandbox"])` with `user: User!`, `sandbox: Sandbox!`, `role: String!`.
- `schema.gql:SandboxActivity` - `@table` with `sandbox: Sandbox!`, `user: User!`, `actionType: String!`, `timestamp: Timestamp!`, `metadata: String`.

## Invariants
- `schema.gql:Collaborator` uses the composite key `["user", "sandbox"]`, so a user has at most one `Collaborator` row per sandbox.
- `schema.gql:User`, `Sandbox`, `Asset`, and `SandboxActivity` declare no explicit `key`, so they use the Data Connect default `id` key (referenced as `id` in [../seed_data.gql](../seed_data.gql) and `example/queries.gql:GetUserSandboxes`).
- Non-null references (`Sandbox.owner`, `Asset.sandbox`, `Collaborator.user`, `Collaborator.sandbox`, `SandboxActivity.sandbox`, `SandboxActivity.user`) require the referenced row to exist on insert.
- `role` (`Collaborator`), `type` (`Asset`), and `actionType` (`SandboxActivity`) are free-form `String!`; no enum is defined in `schema.gql`.
- Changing this schema changes the generated client at `frontend/src/dataconnect-generated` (configured in `../example/connector.yaml:generate.javascriptSdk`); that output is auto-generated and must not be edited by hand.

## Side Effects
- None at runtime; deploying the schema (via `firebase.json:dataconnect.source`) migrates the PostgreSQL database `fdcdb` on Cloud SQL instance `ostrich-sql` (`../dataconnect.yaml:schemas[0].datasource`).

## Verification
- Run: `<test-command>`
