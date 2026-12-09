# auth

## Overview
React context that exposes the Firebase Authentication session to the rest of the app.
It subscribes to Firebase auth state once and provides the current user plus Google sign-in and sign-out actions.

## Interface
- `AuthContext.tsx:AuthProvider({ children })` - provider component; must wrap any component that calls `useAuth` (mounted in `../main.tsx`).
- `AuthContext.tsx:useAuth(): AuthState` - returns `{ user, loading, signIn, logout }`.
- `AuthContext.tsx:AuthState` (internal interface) - `user: User | null` (Firebase `User`), `loading: boolean`, `signIn(): Promise<void>`, `logout(): Promise<void>`.

## Invariants
- `AuthContext.tsx:useAuth` throws `Error("useAuth must be used within AuthProvider")` when called outside an `AuthProvider`.
- `AuthContext.tsx:AuthProvider` starts with `loading = true` and flips it to `false` only after the first `onAuthStateChanged` callback; consumers (see `../App.tsx:App`) must not treat `user === null` as signed-out while `loading` is true.
- `AuthContext.tsx:AuthProvider` registers `onAuthStateChanged` once (empty dependency array) and returns its unsubscribe function as the effect cleanup.

## Side Effects
- `AuthContext.tsx:signIn` calls Firebase `signInWithPopup(auth, googleProvider)`, which opens a Google OAuth popup window.
- `AuthContext.tsx:logout` calls Firebase `signOut(auth)`.
- Uses the shared Firebase singletons `auth` and `googleProvider` from `../firebase.ts`.

## Verification
- Run: `cd frontend && npm run build` (runs `tsc -b` type-checking, then `vite build`; there is no test script).
