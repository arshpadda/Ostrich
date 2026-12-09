# hooks

## Overview
Holds `useChatSocket`, the hook that owns the live WebSocket to the control plane.
It authenticates with a fresh Firebase ID token on every (re)connect, parses server protocol frames, and assembles streaming tokens and tool calls into renderable `ChatMessage` objects.

## Interface
- `useChatSocket.ts:useChatSocket(enabled: boolean): UseChatSocket` - connects only while `enabled` is true.
- `useChatSocket.ts:UseChatSocket` (internal interface, return shape):
  - `status: ConnectionStatus` - one of `idle | provisioning | connected | reconnecting | error` (`../types.ts:ConnectionStatus`).
  - `messages: ChatMessage[]` - ordered message buffer (`../types.ts:ChatMessage`).
  - `error: string | null` - last server `error` frame message.
  - `send(content: string)` - appends a local user message and sends `{"type":"user_message","content":...}`.
  - `cancel()` - sends `{"type":"cancel"}`.
  - `setHistory(messages)` - replaces the whole message buffer (used to seed persisted history).
- Consumes `../types.ts:ServerFrame` frames: `system` (`sandbox_provisioning`, `connected`, `sandbox_expired`, `cancelled`), `token`, `tool_call`, `message`, `error`.

## Invariants
- `useChatSocket.ts:connect` never opens a second socket while one is connecting or open: it returns early when `connectingRef.current` is set or `wsRef.current.readyState` is `CONNECTING`/`OPEN`, and re-checks after the token `await`. This guards against React StrictMode remounts creating duplicate sockets, each of which would claim its own sandbox session.
- `useChatSocket.ts:connect` aborts without connecting if no ID token is available or `closedByUs.current` is set (unmounted during the token fetch).
- `useChatSocket.ts:upsertBot` keys bot messages by server `message_id` with `role === "bot"`; frames for an unknown id create a new bot message with `streaming: true`.
- `useChatSocket.ts:handleFrame` sets `streaming: false` on a `message` frame (final content replaces accumulated tokens) and on a `system`/`cancelled` frame that carries `message_id`.
- `useChatSocket.ts:handleFrame` (`tool_call` with `status: "done"`) completes the first matching `running` call with the same tool name, or appends a new `done` entry if none is running.
- `useChatSocket.ts:handleFrame` clears `error` on a `system`/`connected` frame.
- `useChatSocket.ts:send` ignores whitespace-only input and trims content; local user messages use id `local-${Date.now()}`.
- `useChatSocket.ts:ws.onclose` reconnects with capped exponential backoff plus jitter: `min(30000, 1000 * 2 ** attempt) + random * 500` ms; `ws.onopen` resets the attempt counter. No reconnect happens after an intentional close (`closedByUs`).
- Malformed (non-JSON) frames are silently ignored in `useChatSocket.ts:ws.onmessage`.

## Side Effects
- Network: opens `WebSocket` to `${WS_URL}/ws/chat?token=<Firebase ID token>` (`../config.ts:WS_URL`), token from `auth.currentUser.getIdToken()` (`../firebase.ts:auth`).
- Network: `send` and `cancel` write JSON frames to the open socket (no-op if no socket).
- Timers: `setTimeout` reconnect scheduling in `ws.onclose`; cleared and the socket closed in the effect cleanup when `enabled` changes or the component unmounts.

## Verification
- Run: `cd frontend && npm run build` (runs `tsc -b` type-checking, then `vite build`; there is no test script).
