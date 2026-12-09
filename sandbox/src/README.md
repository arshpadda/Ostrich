# Sandbox Agent Package (`src`)

## Overview

The `src` package is the agent worker that runs inside each sandbox pod.
`main.py` receives user messages over an HTTP intake (`POST /deliver`, built in `delivery.py`), runs one LangGraph ReAct turn per message, streams `token` / `tool_call` frames on a per-sandbox Redis pub/sub channel, and sends the final reply to the control plane through a retrying HTTP callback.
Redis is still used for live streaming frames and for inbound `cancel`, but user prompts no longer arrive on it.
`agent.py` builds the LangGraph graph, `tools.py` defines the tools the model may call, `kernel.py` owns a persistent Jupyter (ipykernel) subprocess backing the `execute_python` tool, and `protocol.py` is a pure (no I/O) mapping from LangGraph `astream_events` events to wire frames.
The wire protocol is defined in [`system_design/08_frontend_streaming.md`](../../system_design/08_frontend_streaming.md) and the durable delivery path in [`system_design/12_durable_delivery.md`](../../system_design/12_durable_delivery.md).

## Interface

### `main.py` (worker entry point, `python -m src.main`)

- `main.py:main()` - async entry point: starts the Prometheus metrics server, starts `kernel.py:kernel_session`, builds the graph, subscribes to `CHANNEL_NAME`, serves the intake app on `INTAKE_PORT`, runs a dispatch loop over the intake queue, and listens on Redis for `cancel`.
- `main.py:process_turn(agent, redis_client, state, user_text, message_id, on_final=None) -> dict` - streams one turn, publishes `token` / `tool_call` frames, then delivers the final content to `on_final(content)` if given, else publishes a final `message` frame on Redis; returns the updated state.
- `main.py:SANDBOX_ID` - `SANDBOX_ID` env var, else `socket.gethostname()`.
- `main.py:CHANNEL_NAME` - `channel:sandbox:{SANDBOX_ID}`.
- `main.py:REDIS_URL` - `REDIS_URL` env var, default `redis://localhost:6379`.
- `main.py:INTAKE_PORT` - `INTAKE_PORT` env var, default `8080`.
- `main.py:MAX_HISTORY_MESSAGES` - `40`.
- `main.py:_trim_history`, `main.py:_friendly_error`, `main.py:_final_frame` - internal helpers (history trimming, provider error to user message mapping, final `message` frame construction).
- Inner closures of `main.py:main`: `_send_reply` (callback POST with live fallback), `_run_turn`, `_cancel_current`, `_start_turn`, `_dispatch_loop`.
- Inbound:
  - HTTP `POST /deliver` (see `delivery.py`) - each accepted payload starts a new turn using `content` and optional `trace_context`.
  - Redis `{"type": "cancel"}` on `CHANNEL_NAME` - cancels the in-flight turn; all other Redis messages are ignored (`main.py:main`).
- Outbound frames published on `CHANNEL_NAME`:
  - `token` and `tool_call` (from `protocol.py:event_to_frames`).
  - `{"type": "message", "message_id", "role": "bot", "content", "done": true}` (`main.py:_final_frame`) - only when `on_final` is not given, or as the live fallback after the reply callback fails (`main.py:main._send_reply`).
  - `{"type": "error", "message"}` (`main.py:main._run_turn`).
  - `{"type": "system", "event": "cancelled", "message_id"}` (`main.py:main._cancel_current`).
- Outbound reply callback (`main.py:main._send_reply` via `delivery.py:post_reply`): POST to the delivery's `callback_url` with `{"message_id", "sandbox_name", "stream_message_id", "content", "token"}`, where `token` is the delivery's `callback_token`.
- OpenTelemetry instruments (`main.py` module level): counters `sandbox.messages.received`, `sandbox.tool_calls`, `sandbox.turn.errors`; histogram `sandbox.turn.latency`.

### `delivery.py` (durable delivery edges)

- `delivery.py:make_intake_app(sandbox_id, queue) -> aiohttp.web.Application` - routes `POST /deliver` and `GET /healthz` (returns `ok`).
  - `/deliver` responses: `400` `invalid json`; `400` `missing fields`; `409` `wrong sandbox`; `202` `{"status": "duplicate"}`; `202` `{"status": "accepted"}` after `queue.put_nowait(data)`.
- `delivery.py:post_reply(url, payload, *, attempts=6, base_delay=1.0, sleep=asyncio.sleep) -> bool` - POSTs the reply with capped exponential backoff; `True` on any status `< 300`.
- `delivery.py:REQUIRED_FIELDS` - `("message_id", "content", "callback_url", "callback_token")`.
- `delivery.py:SEEN_LIMIT` - `1000` remembered message ids.

### `kernel.py` (persistent Python kernel)

- `kernel.py:KernelSession(execute_timeout=DEFAULT_EXECUTE_TIMEOUT)` - wraps one `jupyter_client.AsyncKernelManager` kernel.
  - `start()` - launches the kernel and connects channels; idempotent.
  - `execute(code) -> ExecutionResult` - runs code and collects io_pub output until the kernel reports `idle`.
  - `restart()` - restarts the kernel, discarding the namespace.
  - `shutdown()` - tears down channels and the kernel.
- `kernel.py:ExecutionResult` - fields `status`, `stdout`, `result`, `displays`, `error`, `execution_count`, `namespace_reset`; `to_dict()` truncates `stdout`.
- `kernel.py:kernel_session` - module-level singleton started in `main.py:main` and used by `tools.py:execute_python`.
- Constants: `DEFAULT_EXECUTE_TIMEOUT` (`60.0` s), `MAX_STREAM_CHARS` (`16_384`), `KERNEL_START_TIMEOUT` (`30.0` s), `KERNEL_SHUTDOWN_TIMEOUT` (`10.0` s).

### `agent.py`

- `agent.py:build_graph() -> CompiledStateGraph` - compiles a `StateGraph(State)` with nodes `chatbot` and `tools`, edges `START -> chatbot`, `chatbot -> tools_condition`, `tools -> chatbot`; binds tools `get_weather`, `execute_bash`, `execute_python`, `read_file`, `write_file`, `save_workspace`.
- `agent.py:State` - `TypedDict` with `messages: Annotated[list, add_messages]`.
- `agent.py:GEMINI_OPENAI_BASE` - Gemini OpenAI-compatible base URL used for local runs.
- `agent.py:_build_llm(model)`, `agent.py:_normalize_model(name)` - internal helpers.
- Config env vars: `LLM_MODEL` (default `gemini-2.5-flash`), `FALLBACK_LLM_MODEL`, `GEMINI_API_KEY`, `LITELLM_PROXY_URL` (default `http://litellm-proxy.ai-gateway.svc.cluster.local:4000`), `LITELLM_API_KEY`.

### `tools.py` (LangChain `@tool` functions)

- `tools.py:get_weather(location)` - fetches `https://wttr.in/{location}?format=3`.
- `tools.py:execute_bash(command)` - runs a shell command (fresh shell per call, no persisted state).
- `tools.py:execute_python(code)` - async tool; runs code in `kernel.py:kernel_session` and returns `ExecutionResult.to_dict()` as JSON.
- `tools.py:read_file(filepath)` - reads a file inside the workspace.
- `tools.py:write_file(filepath, content)` - writes a file inside the workspace.
- `tools.py:save_workspace()` - zips `/workspace` and uploads it to GCS.
- Input schemas: `GetWeatherInput`, `ExecuteBashInput`, `ExecutePythonInput`, `ReadFileInput`, `WriteFileInput`, `SaveWorkspaceInput`.
- Limits: `MAX_BASH_OUTPUT` (16,384 chars), `MAX_READ_BYTES` (256 KiB), `MAX_WORKSPACE_ZIP_BYTES` (100 MiB).
- Config env vars: `WORKSPACE_DIR` (default `/workspace`), `GCS_BUCKET_NAME` (default `ostrich-agent-workspaces`), `USER_ID` (default `local-test`), `GOOGLE_APPLICATION_CREDENTIALS`.

### `protocol.py` (pure, no I/O)

- `protocol.py:event_to_frames(event, message_id) -> list[dict]` - `on_chat_model_stream` to `token`, `on_tool_start` to `tool_call` (`status: running`), `on_tool_end` to `tool_call` (`status: done`, `result_preview`); all other events yield `[]`.
- `protocol.py:final_state_from_event(event) -> dict | None` - returns the `on_chain_end` output when it is a dict with a `messages` list.
- `protocol.py:RESULT_PREVIEW_LIMIT` - `280` chars.

## Invariants

- At most one turn runs at a time; a new delivered message cancels the in-flight turn before starting a new one (`main.py:main._start_turn`, `_cancel_current`).
- Delivered messages start strictly in arrival order through a single `asyncio.Queue` consumed by `_dispatch_loop`; `cancel` bypasses the queue via Redis (`main.py:main`).
- `/deliver` answers `202` only after the message is queued, which is what lets the dispatcher ack it (`delivery.py:make_intake_app.deliver`).
- `/deliver` rejects payloads missing any non-empty string field in `REQUIRED_FIELDS` (`400`) and payloads whose `sandbox_name` differs from this sandbox's id (`409`) (`delivery.py:make_intake_app.deliver`).
- Redelivery is deduped by `message_id` against an in-memory LRU of `SEEN_LIMIT` ids; duplicates get `202` and are not queued; the set is per process and lost on restart (`delivery.py:make_intake_app`).
- `post_reply` returns `False` without retrying on a 4xx other than 429; otherwise it retries on 5xx, 429, `aiohttp.ClientError`, and `asyncio.TimeoutError`, sleeping `min(base_delay * 2**attempt, 30)` s between attempts, with a 15 s total timeout per request (`delivery.py:post_reply`).
- The reply callback runs as a detached task so a later cancel or new prompt cannot drop an already-computed reply; on shutdown `main` waits up to 20 s for pending reply tasks (`main.py:main.on_final`, `main.py:main` `finally`).
- If the reply callback is exhausted, the reply is published live as a `message` frame and logged as an error; it is not persisted (`main.py:main._send_reply`).
- On error or cancellation the unanswered `HumanMessage` is popped so history stays consistent; `asyncio.CancelledError` is caught explicitly because it is a `BaseException` (`main.py:process_turn`).
- History is trimmed to `MAX_HISTORY_MESSAGES` before each turn, starting at a `HumanMessage` boundary so tool-call/tool-result pairs are never orphaned (`main.py:_trim_history`).
- The final reply content comes from the graph's final state (`protocol.py:final_state_from_event`), not from accumulated token deltas (`main.py:process_turn`).
- Cancelling during a blocking tool (for example `subprocess.run` in `execute_bash`) only takes effect at the next await boundary (`main.py:_cancel_current` comment).
- A kernel start failure at boot is logged and does not stop the worker (`main.py:main`); `KernelSession.execute` starts or restarts a missing or dead kernel and sets `namespace_reset = True` (`kernel.py:KernelSession._ensure_alive`).
- Kernel executions are serialized by one `asyncio.Lock` (`kernel.py:KernelSession.execute`).
- An execution exceeding `execute_timeout` is interrupted (SIGINT via `interrupt_kernel`), not killed, so the namespace survives; the result is an error with `ename` `TimeoutError`, and the remaining io_pub traffic is drained (`kernel.py:KernelSession.execute`, `_drain_until_idle`).
- `read_file` and `write_file` reject any path that resolves outside the workspace root, including `..` and absolute escapes (`tools.py:_resolve_in_workspace`).
- `execute_bash` is not path-confined and has a 60 second timeout; output is truncated to `MAX_BASH_OUTPUT` (`tools.py:execute_bash`).
- `save_workspace` archives the hardcoded `/workspace` path, not `WORKSPACE_DIR` (`tools.py:save_workspace`).
- `get_weather`, `execute_bash`, `read_file`, `write_file`, and `save_workspace` return a JSON string `{"status", "data", "error_message"}`; `execute_python` returns the `ExecutionResult.to_dict()` shape, including on transport failure; all report failures in the payload instead of raising (`tools.py`).
- `execute_python` is async-only and cannot run under a synchronous graph `invoke` (`tools.py:execute_python`).
- `tool_call` result previews are truncated to `RESULT_PREVIEW_LIMIT`; the full tool result still reaches the model (`protocol.py:_tool_output_preview`).
- LLM selection: direct Gemini endpoint only when `GEMINI_API_KEY` is set and `LITELLM_PROXY_URL` is not; otherwise the LiteLLM proxy (`agent.py:_build_llm`).
- Provider prefixes such as `gemini/` are stripped from model names (`agent.py:_normalize_model`).
- If `FALLBACK_LLM_MODEL` is set, the primary model falls back to it via `with_fallbacks` (`agent.py:build_graph`).
- The system prompt is read from `../system_prompt.txt` at graph build time; the file must exist (`agent.py:build_graph`).
- The `chatbot` node is async so token deltas surface through `astream_events` (`agent.py:build_graph.chatbot`).

## Side Effects

- Redis: subscribes to `channel:sandbox:{SANDBOX_ID}` for `cancel` and publishes JSON frames on it (`main.py:main`, `main.py:process_turn`).
- HTTP server: aiohttp intake on `0.0.0.0:INTAKE_PORT` serving `/deliver` and `/healthz` (`main.py:main`, `delivery.py:make_intake_app`).
- HTTP client: reply callback POSTs to the dispatcher-supplied `callback_url` carrying the per-delivery `callback_token` (`delivery.py:post_reply`, `main.py:main._send_reply`).
- Starts a Prometheus HTTP server on `0.0.0.0:METRICS_PORT` (default `8000`); a bind failure is logged and ignored (`main.py:main`).
- Subprocess: launches one ipykernel process for the pod's lifetime and shuts it down on exit (`kernel.py:KernelSession.start`, `main.py:main` `finally`); kernel state persists across turns and conversations within the pod (`kernel.py` module docstring).
- Import time: configures global OTel meter, logger, and (if `OTEL_EXPORTER_OTLP_ENDPOINT` is set) tracer providers; sets `litellm.success_callback` / `failure_callback` to `["opentelemetry"]`; replaces handlers on the `sandbox-agent` logger with a JSON stdout handler (`main.py` module level).
- Continues the caller's trace via `opentelemetry.propagate.extract` on `trace_context` (`main.py:main._run_turn`).
- Network: LLM calls to Gemini or the LiteLLM proxy (`agent.py:_build_llm`); HTTP GET to `wttr.in` (`tools.py:get_weather`); GCS upload to `gs://{GCS_BUCKET_NAME}/{USER_ID}/workspace.zip` (`tools.py:save_workspace`).
- Process execution: arbitrary shell commands with `shell=True` (`tools.py:execute_bash`); arbitrary Python in the kernel (`tools.py:execute_python`).
- Filesystem: reads/writes/creates directories under the workspace (`tools.py:read_file`, `tools.py:write_file`); writes and deletes `/tmp/workspace.zip` (`tools.py:save_workspace`).
- `save_workspace` skips the GCS upload when neither `GOOGLE_APPLICATION_CREDENTIALS` nor a `cloud.google.com` env key is present (`tools.py:save_workspace`).

## Verification

- Run: `cd sandbox && uv run pytest`
