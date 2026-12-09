# src

## Overview
Python package root of the `ostrich-app` project (`[tool.hatch.build.targets.wheel] packages = ["src"]` in `backend/pyproject.toml`).
It holds the process entry point and the control plane package.

## Interface
- `main.py:start() -> None` - runs `uvicorn` on `src.controlplane.server:app` at `0.0.0.0:8000` with `reload=True`.
- `python -m src.main` calls `start()` (the container `CMD` in the repository's `backend.Dockerfile`).
- Subpackages:
  - [controlplane](./controlplane/README.md) - FastAPI control plane application (REST, WebSocket chat, Pub/Sub publishing of user messages, and the internal sandbox reply callback).

## Invariants
- Imports use the `src.` prefix (for example `src.controlplane.server:app`, `src.controlplane.core.config.TORTOISE_ORM`), so commands must run from `backend/`.

## Side Effects
- `main.py:start` binds TCP port 8000 on all interfaces and starts the uvicorn file-watching reloader.

## Verification
- Run: `cd backend && uv run pytest tests`
