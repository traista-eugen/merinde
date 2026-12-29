# 0010: Our own backend in Go with Postgres

- **Status:** accepted; supersedes [0004](0004-backend.md)
- **Date:** 2026-12-28
- **Changes:** [0008](0008-ai-providers.md) (keys encrypted by our program instead of Vault; admins added with `merinde admin add`) and [0009](0009-web-admin.md) (served by the program; no project URL or publishable key)

## Context

The app starts with two users: one household. Hosted Supabase is free at that size, but pauses after 7 days without use and has no backups; without those limits it costs $25 a month. Running its seven services ourselves is more than one household needs. We want one backend that is ours, small and cheap to run. Nothing is deployed yet, so no data has to move.

## Options considered

1. **Go, one program, plus Postgres.**
2. **Rust, one program, plus Postgres.** Uses the least CPU and memory, but is slower to write and change. Most of a request is spent waiting for Postgres or an AI provider, where the language makes no visible difference.
3. **Self-hosted Supabase.** Tried on 2026-12-28: it works, in about 280 MB when idle, but it is seven services to update and understand.
4. **Hosted Supabase** ([0004](0004-backend.md)).

## Decision

Option 1. One Go program serves the API, live updates, photos, the AI calls, the admin website and HTTPS. Postgres is the only other service. The design is in [backend.md](../backend.md).

- **Postgres keeps the rules.** The tables, functions and Row Level Security we wrote stay, so a forgotten filter in Go can't show one household's data to another. SQL injection still could: see the rule in [backend.md](../backend.md#who-sees-what). Photos and the few operations with more rights are checked in Go, and get their own tests with a user from another household.
- **The app keeps its screens.** It reaches the backend through service protocols, so only the classes behind them change.

## Consequences

- Sign-in, sessions and live updates are now our code, and ours to keep secure. That code gets its own tests and a security review before anyone else uses the app.
- No Supabase SDK, dashboard, Vault or Edge Functions. The TypeScript functions are rewritten in Go.
- Backups and updates are our job.
- Android needs a small API client of its own instead of an SDK.
