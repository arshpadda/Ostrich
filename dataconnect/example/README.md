# Data Connect Connector: example

## Overview
The `example` connector (`connector.yaml:connectorId`) defines the GraphQL operations clients may call against the schema in [../schema/README.md](../schema/README.md).
It also configures generation of the JavaScript SDK consumed by the frontend.

## Interface
- `queries.gql:CreateUserAccount($username, $email, $avatarUrl, $bio)` - mutation, `@auth(level: PUBLIC)`, calls `user_insert`.
- `queries.gql:CreateNewSandbox($title, $description, $themeColor)` - mutation, `@auth(level: USER)`, calls `sandbox_insert`.
- `queries.gql:AddAssetToSandbox($sandboxId: UUID!, $type, $positionX, $positionY, $content, $label)` - mutation, `@auth(level: USER)`, calls `asset_insert`.
- `queries.gql:GetUserSandboxes` - query, `@auth(level: USER)`, returns `sandboxes { id title createdAt assets_on_sandbox { type label positionX positionY } }`.
- `connector.yaml:generate.javascriptSdk` - emits package `@dataconnect/generated` to `../../frontend/src/dataconnect-generated` (`react: false`, `angular: false`); `frontend/package.json` depends on it as `file:src/dataconnect-generated`.

## Invariants
- `queries.gql:CreateNewSandbox` sets `ownerId_expr: "auth.uid"` and `createdAt_expr: "request.time"`; callers cannot choose the owner or creation time.
- `queries.gql:GetUserSandboxes` filters `ownerId: {eq_expr: "auth.uid"}`, so it returns only sandboxes owned by the caller.
- `queries.gql:CreateUserAccount` does not set `id`, so the new `User.id` is not tied to `auth.uid`; ownership checks above compare `Sandbox.ownerId` to `auth.uid`.
- `queries.gql:AddAssetToSandbox` accepts any `sandboxId` from an authenticated user; no ownership or collaborator check is expressed in the operation.
- `frontend/src/dataconnect-generated` is auto-generated from this connector; regenerate it instead of editing it.

## Side Effects
- `CreateUserAccount`, `CreateNewSandbox`, and `AddAssetToSandbox` insert rows into the `User`, `Sandbox`, and `Asset` tables of the Cloud SQL datasource.
- SDK generation writes files under `frontend/src/dataconnect-generated` (`connector.yaml:generate.javascriptSdk.outputDir`).

## Verification
- Run: `<test-command>`
