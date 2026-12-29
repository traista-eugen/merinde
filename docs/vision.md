# Vision

> **One-line pitch:** A household food app: AI recipes you refine in place, meal plans that use what you have before it expires, and a shared shopping list that knows which shop is cheapest.

_Updated 2026-10-28. Items marked (proposed) need confirming._

## Context

- Built for the [Meta Global AI Developer Hackathon 2026](https://dev.meta.ai), using Meta's Muse models. Submission due **4 Nov 2026, 9:00 PM ET**.
- Entered in the **indie track**: judged on creativity, technical ambition and whether it works.
- Real users from day one: our own family. After that, open to other households.
- **Market:** Romania first (RON), then the rest of Europe (EUR).
- **Platforms:** iOS first for the hackathon; Android follows.

## Problem

- Generating recipes in a general chatbot works, but refining one is painful: every change ("less salt", "no eggs") makes the conversation longer, and the current version of the recipe gets lost in the scroll.
- Planning the next few days of meals, checking what's at home and writing a shopping list are separate chores, split across family members, apps and memory.
- Food goes bad because nobody tracks what expires when.
- Grocery spending is hard to follow, price increases go unnoticed, and it's unclear which shop is cheapest for what you buy.

## Target users

- **Primary:** households that cook at home and plan meals a few days ahead: several people sharing one pantry, one shopping list and one budget.
- **First users:** our own family.
- Anyone can sign up (closed until confirmation emails work, [#52](https://github.com/traista-eugen/merinde/issues/52)) and create or join a household.

## Value proposition

- **One recipe, one place:** ask for a change and the recipe updates in place, with history. Missing an ingredient or fancy something different? Make a variant instead of starting over.
- **Knows your kitchen:** plans and recipes use what you already have, starting with what expires first.
- **Shared by the household:** everyone sees the same pantry, plan and shopping list, live, and every recipe respects each member's diets and allergies.
- **Almost no typing:** scan receipts, barcodes and expiry labels; type or say a quick list.
- **Spend less:** receipts track spending and prices per shop. Prices are pooled anonymously across all households, so the app can suggest where your list is cheapest, even at shops you haven't visited.

## What success looks like

- **Hackathon:** a working demo of the full loop on a phone by 4 Nov.
- The family uses it daily: recipe changes happen in the app, shopping is done from the list.
- Less food expires unused.
- Monthly grocery spending and the cheapest shop are visible without manual bookkeeping.

## Non-goals

- Web or desktop apps: mobile only, native iOS and Android. (decided, [0002](decisions/0002-native-mobile-apps.md)) The one exception is a website for the admin ([0009](decisions/0009-web-admin.md)).
- A general-purpose chatbot. (proposed)
- A diet or calorie-coaching app: nutrition is shown, and you can set your own calorie goal, but the app doesn't propose one, advise or judge. (proposed, [0013](decisions/0013-calorie-goal.md))
- Grocery delivery or ordering from stores. (proposed)
- General personal finance: spending tracking covers groceries only. (proposed)
