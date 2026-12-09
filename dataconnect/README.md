# Data Connect Service

## Overview
Firebase Data Connect service `ostrich` (`dataconnect.yaml:serviceId`) in `us-central1`, backed by PostgreSQL database `fdcdb` on Cloud SQL instance `ostrich-sql`.
The root `firebase.json:dataconnect.source` points here, and the local emulator stores data in `dataconnect/.dataconnect/pgliteData` (`firebase.json:emulators.dataconnect.dataDir`).
This directory holds the service config, the schema, the connector, and seed data.

## Interface
- `dataconnect.yaml` - `schemas[0].source: "./schema"`, `connectorDirs: ["./example"]`; `schemaValidation` is commented out.
- `seed_data.gql:CreateSeedData` - `@transaction` mutation that inserts users `alice` and `bob` (`user_insertMany`), sandbox `Alice's Sandbox` owned by `alice` (`sandbox_insertMany`), and `bob` as `editor` collaborator on it (`collaborator_insertMany`).
- schema: [./schema/README.md](./schema/README.md) - `@table` types `User`, `Sandbox`, `Asset`, `Collaborator`, `SandboxActivity`.
- example: [./example/README.md](./example/README.md) - connector operations `CreateUserAccount`, `CreateNewSandbox`, `AddAssetToSandbox`, `GetUserSandboxes`, and JS SDK generation to `frontend/src/dataconnect-generated`.

## Invariants
- `seed_data.gql:CreateSeedData` uses fixed UUIDs (`550e8400-...-440000`, `550e8400-...-440001`, `a1b2c3d4-...-abcd`); running it twice conflicts on those `id` keys, and `@transaction` rolls back the whole batch.
- `seed_data.gql:CreateSeedData` inserts in dependency order (users, then sandbox, then collaborator) to satisfy the non-null references in `schema/schema.gql`.
- `frontend/src/dataconnect-generated` is auto-generated from `example/connector.yaml`; do not edit it by hand.

## Side Effects
- `seed_data.gql:CreateSeedData` writes rows to the `User`, `Sandbox`, and `Collaborator` tables.
- Deploying this directory provisions or migrates the Cloud SQL datasource declared in `dataconnect.yaml:schemas[0].datasource`.

## Verification
- Run: `<test-command>`
