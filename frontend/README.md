# frontend

## Overview
Ostrich web client: a React 19 + TypeScript single-page app built with Vite and styled with Tailwind CSS v4.
Users sign in with Google through Firebase Authentication, then chat with their sandboxed AI agent over a WebSocket to the backend control plane, with chat history loaded over HTTP.
`index.html` loads `/src/main.tsx` into `<div id="root">`.

## Interface
- `vite.config.ts:default` - `defineConfig({ plugins: [react(), tailwindcss()] })` using `@vitejs/plugin-react` and `@tailwindcss/vite`; no dev-server proxy or other options are configured.
- `package.json` scripts: `dev` (`vite`), `build` (`tsc -b && vite build`), `preview` (`vite preview`).
- Subdirectories:
  - [src](./src/README.md) - application source: entry point, auth context, UI components, WebSocket hook, HTTP API client, and wire-protocol types.

## Invariants
- `tsconfig.json` uses `strict`, `noUnusedLocals`, `noUnusedParameters`, and `noFallthroughCasesInSwitch` with `noEmit`, over `include: ["src"]`; `npm run build` fails on any type error.
- Runtime configuration is supplied only through `VITE_*` env vars typed in `src/vite-env.d.ts:ImportMetaEnv` (backend URL `VITE_API_URL`, Firebase web config `VITE_FIREBASE_*`), which Vite inlines at build time.

## Side Effects
- `npm run build` writes the production bundle to `dist/` (Vite default output directory).
- At runtime the app calls the backend at `VITE_API_URL` (HTTP and WebSocket) and Firebase Authentication; see [src](./src/README.md).

## Verification
- Run: `cd frontend && npm run build` (there is no test script; the build runs `tsc -b` type-checking).
