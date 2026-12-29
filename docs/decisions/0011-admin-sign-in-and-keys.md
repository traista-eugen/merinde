# 0011: Admin sign-in and AI keys on our own backend

- **Status:** accepted
- **Date:** 2026-12-28
- **Changes:** [0009](0009-web-admin.md) (host, sign-in) and [0008](0008-ai-providers.md) (where keys are kept)

## Context

The admin website used Supabase for sign-in with a second step, and Supabase Vault for the AI keys. Both go with [0010](0010-own-go-backend.md). A stolen admin sign-in can replace keys for all users, and a stolen database backup must not contain usable ones.

## Options considered

1. **Second step:** a code from an authenticator app; passkeys; none, with the website reachable only through a tunnel.
2. **Session:** a cookie that JavaScript can't read; a token in the page, as before.
3. **Keys:** encrypted in the database with one master key from the server's settings; only in the settings file; an outside key service.

## Decision

- **An authenticator code (TOTP) at every sign-in.** Works with any app and needs no outside service. Passkeys resist fake sign-in pages, and can be added later.
- **Only someone on the server makes an admin:** `merinde admin add`, as the database's owner. The running program has no right to.
- **A short session of its own** in an HttpOnly, SameSite=Strict cookie, under its own host name.
- **Part of the Go program,** as plain embedded files. No build step, no second host.
- **One master key** (`MERINDE_MASTER_KEY`) for the AI keys and the authenticator secrets, with AES-256-GCM.

## Consequences

- A copy of the database alone gives no AI key and no codes. Someone who takes over the running server gets both.
- The master key has to be backed up apart from the database. Without it the AI keys are entered again, and each admin runs `reset-code`.
- Whoever knows the password during the hour after `admin add` can set up their own authenticator, so it is done at once.
- One dependency more, for drawing the QR code (`rsc.io/qr`, no dependencies of its own).
