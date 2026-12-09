# Ostrich Sandbox

This is the Ostrich autonomous coding agent sandbox.

## Overview

The sandbox is the Python project (`ostrich-sandbox`, see `pyproject.toml`) that runs the autonomous coding agent inside each sandbox pod.
The production worker lives in [`./src`](./src/README.md).
It receives user messages over an HTTP `POST /deliver` intake, streams `token` / `tool_call` frames and receives `cancel` on a per-sandbox Redis pub/sub channel, and returns final replies to the control plane through a retrying HTTP callback (see [`system_design/12_durable_delivery.md`](../system_design/12_durable_delivery.md)).
`cli.py` is a local interactive REPL around the same LangGraph agent, for testing without Redis or the control plane.
`system_prompt.txt` holds the agent's system prompt and is loaded by `src/agent.py:build_graph`.

## Interface

- [`./src/README.md`](./src/README.md) - agent worker package: `src.main:main` (worker entry point), `src.delivery` (`/deliver` intake and `post_reply` callback), `src.kernel:kernel_session` (persistent Jupyter kernel), `src.agent:build_graph`, tools (`execute_bash`, `execute_python`, `read_file`, `write_file`, `save_workspace`, `get_weather`), and the wire-frame mapping in `src.protocol`.
- `cli.py:run_cli()` - interactive REPL: reads lines from stdin, appends a `HumanMessage`, calls `agent.invoke(state)`, and prints the last message; `exit` / `quit`, `Ctrl-C`, or EOF exits.
- `system_prompt.txt` - system prompt text read by `src/agent.py:build_graph`; instructs the model to work in `/workspace`, to use `execute_python` for all Python and `execute_bash` for system commands only, to re-run setup after `namespace_reset: true`, and to call `save_workspace` before its final answer.
- `pyproject.toml` - Python `>=3.11`; runtime deps include `aiohttp`, `ipykernel`, `jupyter-client`, `redis==5.2.1`, `langgraph==0.2.65`; wheel packages `src`; pytest `testpaths = ["tests"]`, `pythonpath = ["."]`, `asyncio_mode = "auto"`.

## Invariants

- `cli.py` exits with status `1` at import time if `GEMINI_API_KEY` is unset (`cli.py` module level).
- `cli.py` keeps the full conversation state in memory with no history trimming (`cli.py:run_cli`); trimming exists only in the pod worker (`src/main.py:_trim_history`).
- `cli.py` drives the graph with synchronous `agent.invoke` (`cli.py:run_cli`), but `src/tools.py:execute_python` is an async-only tool, so `execute_python` calls fail under the CLI with `NotImplementedError` (`StructuredTool does not support sync invocation`).
- Imports use the `src.` package prefix, so commands run from the `sandbox` directory (`cli.py`, `src/main.py`, `pyproject.toml:tool.pytest.ini_options.pythonpath`).

## Side Effects

- `cli.py:run_cli` - stdin/stdout I/O plus every side effect of the agent tools (shell execution, Jupyter kernel subprocess, workspace file I/O, GCS upload, HTTP); see [`./src/README.md`](./src/README.md#side-effects).

## Verification

- Run: `cd sandbox && uv run pytest`
