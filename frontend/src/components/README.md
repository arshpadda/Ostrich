# components

## Overview
Presentational and screen-level React components for the Ostrich chat UI.
`ChatView` is the signed-in screen that wires the WebSocket hook, history loading, and the message list together; `Login` is the signed-out screen.
Styling uses Tailwind classes plus CSS custom properties (for example `--color-accent`, `--color-panel`) defined outside this directory.

## Interface
- `ChatView.tsx:ChatView()` - signed-in screen: header with `StatusBar`, user email and Sign out button, error banner, `MessageList`, and `Composer`.
- `Login.tsx:Login()` - signed-out screen with a "Sign in with Google" button that calls `useAuth().signIn`.
- `MessageList.tsx:MessageList({ messages })` - scrollable list of `MessageBubble`, with an empty-state prompt when `messages` is empty.
- `MessageBubble.tsx:MessageBubble({ message })` - `React.memo` component; renders user text as plain pre-wrapped text and bot content as Markdown (`react-markdown` + `remark-gfm`), preceded by one `ToolCallCard` per `message.tools` entry.
- `CodeBlock.tsx:default CodeBlock({ language, value })` - Prism syntax-highlighted code block (`oneDark` theme) with a Copy button.
- `Composer.tsx:Composer({ onSend, onStop, streaming, disabled })` - textarea input; shows Stop while `streaming`, otherwise Send.
- `StatusBar.tsx:StatusBar({ status })` - dot and label for a `ConnectionStatus`, from the `LABELS` table.
- `ToolCallCard.tsx:ToolCallCard({ call })` - collapsible card for a `ToolCall`, showing JSON `args` and `resultPreview` when expanded; icons from `TOOL_ICONS` (`execute_bash`, `read_file`, `write_file`, `save_workspace`, `get_weather`, fallback icon otherwise).

## Invariants
- `ChatView.tsx:ChatView` and `Login.tsx:Login` call `useAuth`, so they must render inside `../auth/AuthContext.tsx:AuthProvider`; `ChatView` also needs a TanStack `QueryClientProvider` (provided in `../main.tsx`).
- `ChatView.tsx:ChatView` loads history with `useQuery` key `["history", user?.uid]`, `enabled: !!user`, `staleTime: Infinity`, and seeds the socket buffer via `setHistory` once the data arrives; history rows map `is_bot` to `role` with empty `tools` and `streaming: false`.
- `ChatView.tsx:ChatView` treats the conversation as streaming when any bot message has `streaming: true`, and disables `Composer` when `status === "error"`.
- `Composer.tsx:Composer` submits on Enter without Shift, ignores whitespace-only input, and clears the textarea after `onSend`.
- `MessageBubble.tsx:MessageBubble` only uses `CodeBlock` for fenced code with a `language-<name>` class; `CodeBlock` is loaded with `React.lazy` so `react-syntax-highlighter` is split into its own chunk, with a plain `<pre>` `Suspense` fallback.
- `MessageBubble.tsx:MessageBubble` is memoized so older messages do not re-render on each streamed token; keep `message` object identity stable for unchanged messages (as `../hooks/useChatSocket.ts:upsertBot` does).
- `StatusBar.tsx:LABELS` is a `Record<ConnectionStatus, ...>`, so every status in `../types.ts:ConnectionStatus` must have an entry.

## Side Effects
- `ChatView.tsx:ChatView` opens the chat WebSocket via `useChatSocket(true)` (`../hooks/useChatSocket.ts`).
- `ChatView.tsx:ChatView` history query calls `ensureUserProfile(user.email)` (when an email exists) then `fetchHistory()` (`../api.ts`), both HTTP requests to the backend.
- `ChatView.tsx:ChatView` Sign out button calls `useAuth().logout` (Firebase sign-out).
- `Login.tsx:Login` calls `useAuth().signIn` (Firebase Google popup).
- `CodeBlock.tsx:CodeBlock` writes to the clipboard via `navigator.clipboard.writeText` and resets the "Copied" label with a 1200 ms `setTimeout`.
- `MessageList.tsx:MessageList` calls `scrollIntoView({ behavior: "smooth" })` on the end sentinel whenever `messages` changes.

## Verification
- Run: `cd frontend && npm run build` (runs `tsc -b` type-checking, then `vite build`; there is no test script).
