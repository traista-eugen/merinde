# 0008: Several AI providers, a small model by default

- **Status:** accepted; the first primary is still to be set by the test in [#73](https://github.com/traista-eugen/merinde/issues/73)
- **Date:** 2026-12-27
- **Updated:** 2026-12-30: Muse Ember 1.1 can be chosen next to Muse Spark, always at high effort ([why](../ai-models.md#muse-ember-tried-as-a-cheaper-model))
- **Changes:** [0003](0003-meta-muse-models.md). Its backend-only, JSON schema and no-`-contributor` rules stay

## Context

We want OpenAI, Anthropic and Gemini available from the first version, next to Meta. The gateway accepted only Muse Spark. Small models now cost about a tenth of Spark, and most of our calls are short: parse a list, read a label, write a recipe.

## Options considered

1. Keep Meta only.
2. Move everything to one other provider.
3. Several providers behind the same gateway, one of them primary.

## Decision

Option 3 ([#69](https://github.com/traista-eugen/merinde/issues/69)):

- **Several providers on at once, one primary for all users.** The others are backups, in order. The admin changes the primary on the admin website, without a deploy ([0009](0009-web-admin.md), [#72](https://github.com/traista-eugen/merinde/issues/72)). Households don't choose.
- **Optional:** a different provider for one task.
- **Admin means whoever runs Merinde,** not a household owner. The role is given only from the Supabase dashboard ([#70](https://github.com/traista-eugen/merinde/issues/70)).
- **The admin puts in the API keys** ([#71](https://github.com/traista-eugen/merinde/issues/71)). They're tested, stored encrypted in Supabase Vault and never shown again. The website sends a key once and never gets it back; every AI call still goes through the backend.
- **Small model by default:** `claude-haiku-5-5` or `gpt-6-luna`, which cost the same. A test on Romanian recipes and receipts ([#73](https://github.com/traista-eugen/merinde/issues/73)) sets the first primary.
- **A stronger model only where that test shows a need.** Likely candidates: 7-day plans and long receipts.
- **The next provider in the list gets one try** when a reply is invalid twice or the primary is down.
- **Gemini is built but stays off** until an admin confirms its age rule is settled: its terms exclude apps "likely to be accessed by individuals under the age of 18", and Merinde is for families.
- **Paid tiers only.** Google may train on what we send to its free tier.
- **The allergy check in code runs whatever the model.**

Prices, limits and sources: [ai-models.md](../ai-models.md#other-providers).

## Consequences

- One provider being down or raising prices doesn't stop the app.
- One family costs about $0.45 a month in AI calls instead of about $4.30, before recipe photos (estimate).
- Four keys, four bills and four sets of data terms to look after. The privacy notice has to name every provider we use.
- A stolen admin account could switch providers or replace keys, though not read them. So sign-in needs a second step, and every change is recorded.
- Each provider needs its own adapter and schema clean-up, and prompts have to be tested on each model we use.
