# src

## Overview
Application source for the Ostrich web client, a React 19 single-page app.
`main.tsx` mounts the provider tree, `App.tsx` gates between the login screen and the chat screen on Firebase auth state, and the chat screen talks to the backend control plane over HTTP (`api.ts`) and a WebSocket (`./hooks/README.md`).
`types.ts` defines the WebSocket wire protocol; its header comment states it mirrors `system_design/08_frontend_streaming.md` at the repository root.

## Interface
- `main.tsx` (entry, loaded by `../index.html`) - renders `<StrictMode><QueryClientProvider><AuthProvider><App/></AuthProvider></QueryClientProvider></StrictMode>` into `#root` and imports `./index.css`.
- `App.tsx:default App()` - shows "Loading..." while `useAuth().loading`, then `ChatView` if signed in, else `Login`.
- `api.ts:fetchHistory(limit = 50, offset = 0): Promise<ChatMessageRow[]>` - `GET ${API_URL}/chat/?limit=&offset=`.
- `api.ts:ensureUserProfile(email: string): Promise<void>` - `GET ${API_URL}/users/me`; if not OK, `POST ${API_URL}/users/` with `{ email }`.
- `api.ts:ChatMessageRow` - `{ id, content, is_bot, created_at }`.
- `config.ts:API_URL` - `import.meta.env.VITE_API_URL`, default `http://localhost:8000`.
- `config.ts:WS_URL` - `API_URL` with the leading `http` replaced by `ws` (so `https` becomes `wss`).
- `firebase.ts:auth` - Firebase `Auth` instance; `firebase.ts:googleProvider` - `GoogleAuthProvider` instance.
- `types.ts:ServerFrame` - discriminated union on `type`: `system` (`event`: `sandbox_provisioning | connected | sandbox_expired | cancelled`, optional `message_id`), `token` (`message_id`, `delta`), `tool_call` (`message_id`, `tool`, optional `args`, `status: running | done`, optional `result_preview`), `message` (`message_id`, `role: "bot"`, `content`, `done: true`), `error` (`message`).
- `types.ts:ToolCall`, `types.ts:ChatMessage` (`id`, `role: user | bot`, `content`, `tools`, `streaming`), `types.ts:ConnectionStatus` (`idle | provisioning | connected | reconnecting | error`).
- `vite-env.d.ts:ImportMetaEnv` - typed optional env vars `VITE_API_URL` and `VITE_FIREBASE_{API_KEY,AUTH_DOMAIN,PROJECT_ID,STORAGE_BUCKET,MESSAGING_SENDER_ID,APP_ID}`.
- Subdirectories:
  - [auth](./auth/README.md) - `AuthProvider` / `useAuth` Firebase session context.
  - [components](./components/README.md) - chat and login UI components.
  - [hooks](./hooks/README.md) - `useChatSocket` WebSocket streaming hook.
  - `dataconnect-generated` - auto-generated Firebase Data Connect SDK (do not edit); declared as the `@dataconnect/generated` dependency in `../package.json` but not imported by any source file here.

## Invariants
- `firebase.ts` calls `initializeApp` at module load, so `auth` and `googleProvider` are module singletons shared by `./auth/AuthContext.tsx`, `api.ts`, and `./hooks/useChatSocket.ts`.
- `firebase.ts:firebaseConfig` reads each field from `VITE_FIREBASE_*` with a hard-coded fallback; the file comment states these are public client identifiers, not secrets, and should be overridden via `.env`.
- `api.ts:authHeaders` sends `Authorization: Bearer <Firebase ID token>` only when `auth.currentUser` exists; otherwise requests go out without auth.
- `api.ts:fetchHistory` throws `Error("Failed to load history: <status>")` on a non-OK response.
- `api.ts:ensureUserProfile` is idempotent by design: it only POSTs when `GET /users/me` is not OK, and it does not check the POST result.
- `main.tsx` renders under `StrictMode`, so effects mount, clean up, and remount in development; `./hooks/useChatSocket.ts:connect` is written to tolerate this.
- `types.ts:ServerFrame` must stay in sync with the backend frame format; `./hooks/useChatSocket.ts:handleFrame` and `./components/StatusBar.tsx:LABELS` are type-checked against it.

## Side Effects
- `firebase.ts` initializes the Firebase app and Auth on import.
- `api.ts:fetchHistory` and `api.ts:ensureUserProfile` make HTTP requests to `API_URL` (`/chat/`, `/users/me`, `/users/`), the latter possibly creating a user record via `POST /users/`.
- `main.tsx` creates a single TanStack `QueryClient` and mounts React into the DOM element `#root`.

## Verification
- Run: `cd frontend && npm run build` (runs `tsc -b` type-checking, then `vite build`; there is no test script).
