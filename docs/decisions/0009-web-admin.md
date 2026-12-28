# 0009: A small website for the admin

- **Status:** accepted; where it runs and how the admin signs in changed in [0011](0011-admin-sign-in-and-keys.md)
- **Date:** 2026-12-27
- **Changes:** [0002](0002-native-mobile-apps.md): "no web app" stays true for households, not for the admin

## Context

Whoever runs Merinde needs to change the AI provider and its API keys for all users at once, without a deploy ([0008](0008-ai-providers.md)). That isn't a household task, and long keys are easier to handle on a computer.

## Options considered

1. An admin section in the iOS app.
2. The Supabase dashboard and backend secrets only.
3. A separate admin website.

## Decision

Option 3 ([#70](https://github.com/traista-eugen/merinde/issues/70), [#76](https://github.com/traista-eugen/merinde/issues/76)):

- **Global:** every setting there applies to all Merinde users.
- **Admins only:** an `app_admin` row, added only from the Supabase dashboard, plus a code from an authenticator app at sign-in. Checked in the backend on every call.
- **Static page** in `admin/`, on its own address. It holds the project URL and publishable key, nothing secret, and does everything through admin functions. Plain HTML, CSS and JavaScript, no dependencies: nothing to keep patched on a page that handles keys.
- **No admin screens in the mobile apps.**

## Consequences

- A stolen phone doesn't open the admin.
- One more thing to build, host and keep secure. It's reachable by anyone on the internet, so the backend check matters more than the page.
- Later app-wide settings have a place to go.
