# Architecture

_Draft, 2026-10-28._

## Tech stack

| Layer | Choice | Status |
|-------|--------|--------|
| iOS app | Swift, SwiftUI; ships first | decided ([0002](decisions/0002-native-mobile-apps.md)) |
| Android app | Kotlin, Jetpack Compose; after the hackathon | decided ([0002](decisions/0002-native-mobile-apps.md)) |
| Backend | Our own: one Go program with Postgres, on a small EU server; plan in [backend.md](backend.md) | decided ([0010](decisions/0010-own-go-backend.md)); parts 1 and 2 of 5 built |
| AI | Anthropic, OpenAI, Gemini or Meta, chosen on the admin website, called only from the backend; details in [ai-models.md](ai-models.md#gateway) | decided ([0008](decisions/0008-ai-providers.md)) |
| Barcode scanning | On device: Apple VisionKit, Google ML Kit | proposed |
| Product and nutrition data | Open Food Facts API | decided ([#24](https://github.com/traista-eugen/merinde/issues/24)) |
| Voice input | On-device speech-to-text, then the same text parser as typed input | proposed |
| Reminders | Local notifications, scheduled on the phone ([below](#ios-app)); push from a scheduled job in the backend can come once there is a paid Apple account ([#25](https://github.com/traista-eugen/merinde/issues/25)) | built |

> **Being replaced:** the code still runs on Supabase, and the rest of this page describes that. Each part of [backend.md](backend.md) updates its section here when it lands; the pantry, plan, list and data model sections already describe `server/`, with what the app sends in [api.md](api.md). Don't add new Supabase features.

## Repo layout

```
ios/         SwiftUI app
android/     Kotlin / Compose app
server/      our Go backend: program, migrations, access rule tests
supabase/    migrations (schema, RLS) and edge functions; replaced by server/, deleted in part 5
admin/       admin website, static
docs/        product and technical docs
```

## iOS app

Details and run instructions: [ios/README.md](../ios/README.md).

- SwiftUI, iOS 17 or newer, iPhone only. Folder-synced Xcode project, so parallel branches don't collide on `project.pbxproj`.
- Backend access through the Supabase Swift SDK (`supabase-swift`, Swift Package Manager). The app holds only the project URL and the publishable (anon) key, from the git-ignored `ios/Config/Local.xcconfig`.
- Sign in with Apple or email and password (Supabase Auth). The UI talks to an `AuthService` protocol, so logic is unit-tested without the network.
- Five tabs in the order of [decision 0007](decisions/0007-navigation.md); each tab root lives in `ios/Merinde/Features/<Tab>/`.
- Households ([#2](https://github.com/traista-eugen/merinde/issues/2)), in `ios/Merinde/Household/`: after sign-in the app reads the user's household. With none, the setup screen offers Create (name it) or Join (code); with one, the tabs open. The Household sheet (button at the top left of every tab) lists members and, for the owner, shows the invite code with a share button. The UI talks to a `HouseholdService` protocol; the real one reads `household` and `member` through Row Level Security and calls `create_household`, `join_household` and `create_invite`. Database refusals map to `HouseholdError` by SQLSTATE (see Access rules).
- Recipes ([#3](https://github.com/traista-eugen/merinde/issues/3)), in `ios/Merinde/Features/Recipes/`: `recipe-generate` writes and saves; the list is read straight from `recipe`, `recipe_variant` and `recipe_version` (each variant's newest version) through Row Level Security. A request runs in `RecipesModel`, not in a screen, so leaving the recipe keeps it going and a toast offers it when it's done. It doesn't survive closing the app, but a recipe the backend saved is in the list on the next load. Stop only stops waiting: the backend may still save the recipe.
- Recipe history ([#6](https://github.com/traista-eugen/merinde/issues/6)): restoring reads the old version's `content` as raw JSON and inserts it with the next number, so fields this app doesn't know survive. If someone else took the number (unique per variant), it tries once more. Notes written by the app or the backend are stored in English (`Restored version 2`, `Written from "…"`) and shown in the reader's language (`ChangeNote`).
- Pantry ([#8](https://github.com/traista-eugen/merinde/issues/8)), in `ios/Merinde/Features/Pantry/`: read straight from `pantry_item`; sections are worked out on the phone.
- Live updates ([#13](https://github.com/traista-eugen/merinde/issues/13)), in `ios/Merinde/Shared/LiveUpdates.swift`: while the app is open, one Realtime channel listens to the household's `shopping_list_item`, `pantry_item` and `meal_plan_entry` rows. An event only says which table changed; the app then reads that table again, once per 250 ms. On every (re)connection it reads all three, so nothing missed offline or in the background matters.
- Expiry reminders ([#39](https://github.com/traista-eugen/merinde/issues/39)), in `ios/Merinde/Features/Reminders/`: `ReminderPlan` turns the pantry and the member's settings into at most two notifications a day for 14 days; `RemindersModel` replaces the pending ones when the pantry loads or changes, and removes them on sign-out. Settings are kept per member on the phone (`UserDefaults`). Known limit: if someone else uses the spinach, this phone still reminds until the app is opened there; the Use soon screen reloads the pantry, so it is right by then.
- Dictation, in `ios/Merinde/Shared/Dictation/`: on the phone only, never through Apple's servers. iOS 26 and newer use `DictationTranscriber`, which knows Romanian (iOS downloads the language the first time). iOS 17 and 18 use `SFSpeechRecognizer` in on-device mode, which has no Romanian; there the app points to the keyboard's own microphone.
- **Invite link:** `merinde://join?code=ABCDEFGH` (custom URL scheme `merinde`). It opens the setup screen with the code filled in; the person still taps Join. The share text carries the link and the code, since some apps don't make custom-scheme links tappable. A web link that also works without the app needs a domain and universal links; add it once there is a domain (the scheme keeps working).

## Components

```mermaid
flowchart LR
    iOS[iOS app] --> Supabase
    Android[Android app] --> Supabase
    Admin[Admin website] --> Supabase
    subgraph Supabase
        Auth[Auth]
        DB[(Postgres + RLS)]
        RT[Realtime]
        Store[Storage: photos]
        Fn[Edge functions]
    end
    Fn -->|"text and images"| AI["Anthropic, OpenAI, Gemini, Meta"]
    iOS -->|"barcode lookup"| OFF[Open Food Facts]
    Android -->|"barcode lookup"| OFF
```

- **Thin apps:** AI calls, ingredient matching and price maths live on the backend, so each is built once and both platforms behave the same.
- **Household privacy:** household data (pantry, plans, lists, recipes, receipts) is only visible to that household's members, enforced by Row Level Security.
- **Shared catalogue:** products, shops, aliases and anonymous price observations are shared by everyone ([0005](decisions/0005-pooled-price-data.md)).
- **Live sharing:** Realtime tells every member's phone which list changed. Our server does the same with one long HTTP answer ([backend.md](backend.md#live-updates)).

## Auth

**Moving to our own server.** Accounts, sessions and Sign in with Apple are built in `server/internal/auth/` ([backend.md](backend.md#accounts)), with the addresses, limits and error codes the app will use. The app switches in part 4 ([#96](https://github.com/traista-eugen/merinde/issues/96)); until then it signs in as described here.

| | Supabase (the app today) | Our server |
|-|--------------------------|------------|
| Session | Access and refresh token | One token, kept in the Keychain |
| New accounts | Open, with a confirmation email | Closed; `merinde user add <email>` |
| Apple without an account | Makes one | Refused (`sign_up_closed`) |
| Same nonce and at least 8 characters | yes | yes |

Today: Supabase Auth ([0004](decisions/0004-backend.md)); the app side is `ios/Merinde/Auth/` (iOS PR [#49](https://github.com/traista-eugen/merinde/pull/49)). Config for local development is in `supabase/config.toml`; a hosted project has to be set to match (checklist below).

| Method | How it works |
|--------|--------------|
| Email and password | Sign up and sign in through the SDK; passwords are at least 8 characters (the app and `minimum_password_length` agree) |
| Sign in with Apple | Native only: the app sends a SHA-256 nonce to Apple, then `signInWithIdToken(provider: apple, idToken, nonce)`. No web flow, so no Apple client secret or redirect URL is needed |
| Session | The SDK keeps the access and refresh tokens in the iOS Keychain and refreshes them (refresh-token rotation is on); it survives restarts. Sign out removes them on the device and revokes them on the server |

- **Accounts don't need an email or a name.** Apple may return a "Hide My Email" relay address or none, and sends the name only to the app (not in the ID token), so the app has to save it. It doesn't yet, so `member.display_name` is usually null until the app asks for one. `email_optional = true`. `supabase/tests/database/auth.test.sql` inserts such users straight into `auth.users` and shows the schema works without an email or a name (create a household, join with an invite). It does not exercise the Auth config.
- **Email confirmation is on** (`enable_confirmations = true`). Supabase links one person's Apple and email sign-ins into one account when the email matches, which is only safe if the password account's email was confirmed; otherwise someone could sign up with another person's address and later share the account when the owner uses Apple. The app already shows "check your email"; the link is opened in the browser, then the user signs in in the app, so no deep link is needed yet. Supabase's built-in email sender only reaches the project team and is limited to a few emails an hour, so **set up custom SMTP before anyone outside the team signs up** ([#52](https://github.com/traista-eugen/merinde/issues/52); until then, test with team addresses). Locally, mail goes to the Supabase Studio's mail catcher (Mailpit, port 54324), the `email_sent = 2` limit isn't enforced without SMTP (three sign-ups in a row worked), and the confirmation link lands on `127.0.0.1:3000`, where nothing runs; the address is still confirmed.
- **Changing auth settings locally:** `npx supabase db reset` (and so `scripts/check-backend.sh`) doesn't reload `config.toml` on a stack that is already running. Run `npx supabase stop` and `npx supabase start` (while no check is running; checks share one stack) before trying a new setting.

### Hosted project checklist

Needs the paid Apple Developer Program ([#25](https://github.com/traista-eugen/merinde/issues/25)); until then email sign-in works and the Apple button fails with a message.

1. Supabase dashboard → Authentication → Providers → **Email**: enabled, **Confirm email on**, minimum password length 8. Under Authentication → URL configuration, set the **Site URL** to a static page we control ("Email confirmed, go back to the app"), with no third-party scripts or analytics: the confirmation link redirects there with the new session's `access_token` and `refresh_token` in the URL fragment (seen on the local stack; not yet tried on a hosted project, so check what the hosted link appends).
2. Providers → **Apple**: enabled; **Client IDs** = the app's bundle ID (placeholder `app.merinde.ios`; use the real one once the Team exists). Leave the secret empty. Keep "Skip nonce checks" off, and allow users without an email.
3. In Apple's developer portal, the App ID needs the Sign in with Apple capability (the app's entitlement is already in `ios/` once PR #49 is merged).
4. Put the project URL and **publishable (anon)** key in `ios/Config/Local.xcconfig` (never the secret key).
5. Try it on a real iPhone: Apple sign-in, email sign-up (confirm the email, then sign in), force-quit and reopen (still signed in), sign out.

Set the hosted project in the dashboard rather than with `npx supabase config push`: that pushes the whole local `config.toml` (local `site_url`, the placeholder bundle ID, and possibly the literal `env(...)` text as the Apple secret if the variable is unset; not tried). If you do use it, read the diff it prints first.

## Web admin

A website where the admin sets the AI providers for all users ([0008](decisions/0008-ai-providers.md), [0009](decisions/0009-web-admin.md)). Built, not deployed: the host is still to be chosen ([#76](https://github.com/traista-eugen/merinde/issues/76)).

| Piece | What it holds | Who can read it |
|-------|---------------|-----------------|
| `admin/site/` | Static page: project URL and publishable key only | Anyone; useless without an admin sign-in |
| `app_admin` | User ids of the admins; rows added only from the dashboard | Nobody through the API, not even with a secret key |
| `ai_provider` | Per provider: place in the order (1 = primary, null = off), model, Vault secret id, last 4 characters, last tests | Admin through `admin-ai`, except the secret id |
| `ai_task_provider` | Optional provider for one task | Admin through `admin-ai` |
| Supabase Vault | The keys, encrypted | Backend, through `ai_routes()` and `ai_provider_key()` |
| `ai_setting_history` | Every change: who, when, from, to; never a key | Admin through `admin-ai` |

- **`admin-ai` function:** on every call checks the token, that the session passed the second step (`aal2`) and `app_admin`; browsers only from `ADMIN_ORIGIN`. The database functions check `app_admin` again. Actions and errors: `supabase/functions/admin-ai/handler.ts`.
- **Changing the order** is one transaction under a lock, so there is always exactly one primary. A page that shows an old order gets a 409 and reloads.
- **Tests:** a key is tried with one minimal call before it's saved, and again before its provider is turned on or made primary (unless it passed in the last 10 minutes). "Test on sample data" runs a recipe, a 3-day plan, a pantry list, a made-up receipt and a made-up label, each with the 72 s a primary with a backup gets.
- **After a change** the page never says "not saved" unless the backend said so: when the answer is lost or unclear it loads the settings again and says what to check.
- **Gemini** needs the age rule confirmed before it's turned on; saving its key isn't enough.
- **Sessions** live in one browser tab and end after 30 minutes without activity. The page checks that, not the server; a copied access token works for up to an hour.
- **Run it locally:** `npx supabase start`, then `npx deno run -A admin/dev.ts --fake-ai` and open <http://localhost:8788>. The test account is `LOCAL_ADMIN` in that file.

### Turning it on for a hosted project

1. Dashboard → Authentication → Multi-factor: turn on **TOTP (app authenticator)**.
2. `supabase secrets set ADMIN_ORIGIN=https://<admin address>` (exactly as the browser shows it, without a `/` at the end; otherwise the page says it can't reach the backend) and `supabase functions deploy admin-ai --no-verify-jwt`.
3. Build with `admin/build.ts` (command at the top of the file) and upload `admin/dist` from a computer. The host must send the headers in `_headers`.
4. Create the admin's account under Authentication → Users, sign in on the page and set up the authenticator.
5. Only then, in the SQL editor: `insert into public.app_admin (user_id) values ('<user id>');`. In the other order, someone who knows the password could set up their own authenticator first.

## AI functions

Each is an edge function that calls the [AI gateway](ai-models.md#gateway) and returns JSON validated against a schema. Every function also takes the app's `locale` and answers in that language ([0006](decisions/0006-app-languages.md)).

| Function | Input | Output |
|----------|-------|--------|
| `recipe-generate` | prompt, pantry, members' diets and allergies | new recipe, with a cover colour 1–6 ([design](design/design-system.md#recipe-covers)) |
| `recipe-edit` | current version, change request | next version of the same variant |
| `recipe-variant` | recipe, missing items or wanted change | new variant |
| `pantry-parse` | free text (typed or transcribed) | items with quantity, unit, estimated expiry |
| `meal-plan` | the meals to plan, who eats, favourites or not; the backend adds pantry, saved recipes, diets and allergies | those meals in the plan, with saved or new recipes |
| `receipt-parse` | receipt photo | shop, date, lines (name, quantity, price), matched products |
| `label-read` | label photo | expiry date |

### `recipe-generate` ([#3](https://github.com/traista-eugen/merinde/issues/3))

`POST /functions/v1/recipe-generate` with the signed-in user's token. `verify_jwt` is off and the handler asks Supabase Auth who the token belongs to (`_shared/user.ts`, as in `pantry-parse`). The code is `supabase/functions/recipe-generate/`.

| Body | Default | |
|------|---------|--|
| `request` | required | What the cook wants, up to 500 characters |
| `locale` | `en` | Language of the recipe |
| `servings` | 4 | 1–20 |
| `usePantry` | `true` | The "Use what's in the pantry" toggle |
| `eaters` | everyone | User ids of the members eating; all must be in the caller's household |
| `today` | server date (UTC) | The household's date, for expiry; the app should send its own |

- **The backend loads the context, not the app.** It reads the caller's household, every member's diets and allergies, and the pantry with the caller's token (Row Level Security applies; no secret key). So the app can't leave an allergy out. The household is the one the token's user belongs to (the function takes the user from Auth, needs that user's own member row, and keeps only that household's rows, so it also holds for a token that skips RLS; a secret key has no user and gets 401).
- **Saved as "Original", version 1** through `create_recipe(...)`, a Postgres function that inserts the recipe, its variant and version 1 in one transaction, with the caller's rights. The change note is `Written from "<request>"` (the history shows it).
- **Allergy conflict:** the recipe is returned but not saved (`saved: false`, `recipe.id: null`) with `allergyConflicts`, so the app shows the allergy card and offers another try. `uncheckedAllergies` come back on a saved recipe too.
- **Reply:** `{ saved, recipe: { id, variantId, versionId, variantName, version, title, cover, content }, eaters: [{ userId, name }], allergyConflicts, uncheckedAllergies }`. `eaters` are the people the check was for, with the names the conflicts use; a member without a name is "Member n" by their place in the household, whoever else is eating. The "isn't eating" button sends the `userId`s back in `eaters`.
- **Errors, retry-safe (nothing is saved):** `400 bad_request` (with a `message`), `401 unauthorized`, `403 no_household`, `502 upstream` / `invalid_output`, `504 timeout`, `500 database`. A lost connection after the save can still leave a recipe the app never saw, so after a retry the list may show it twice.
- **Progress** is the app's: it shows the working state while the request runs and "Try again" on any error, keeping the typed request ([recipes.md](design/recipes.md#working-state-generating)).

### `recipe-edit` ([#4](https://github.com/traista-eugen/merinde/issues/4))

`POST /functions/v1/recipe-edit`, signed in as above. The code is `supabase/functions/recipe-edit/`; what it shares with `recipe-generate` (household, eaters, pantry, errors) is `_shared/kitchen.ts`.

| Body | Default | |
|------|---------|--|
| `variantId`, `version` | required | The variant and the version number on screen |
| `change` | required | What the cook asked for, up to 500 characters |
| `locale`, `usePantry`, `eaters`, `today` | as in `recipe-generate` | |

- **A new version, never an overwrite.** The backend reads the variant's latest version itself, asks for the next one and inserts it as `version + 1`, with the model's one-sentence change note. No chat history is sent or kept.
- **Only what's on screen is changed.** If the latest version isn't `version`, or someone else saves one while the model works (the number is unique per variant), the answer is `409 changed` and nothing is saved.
- **Allergy conflict:** `saved: false`, `version: null` and `allergyConflicts`; the recipe stays as it is.
- **Reply:** `{ saved, version: { id, number, content, changeNote, createdBy, createdAt }, changes: { ingredients, steps }, eaters, allergyConflicts, uncheckedAllergies }`. `changes` are positions in the new content of what is new or different, for the highlights. Lines that only moved don't count.
- **Errors, nothing saved:** as in `recipe-generate`, plus `404 not_found` and `409 changed`.
- **In the app:** `RecipesModel.changes` keeps the last change per recipe while it runs, also when the cook leaves the screen. After any failure except "offline" it loads the recipes again: the answer may have been lost after the save, and then "hasn't changed" would be wrong. Undo is the history's restore of the version from before ([#6](https://github.com/traista-eugen/merinde/issues/6)).

### `recipe-variant` ([#5](https://github.com/traista-eugen/merinde/issues/5))

`POST /functions/v1/recipe-variant`: the same body as `recipe-edit`, with `request` ("no eggs", "chicken instead of tofu") in place of `change`, and the same refusals.

- **Saved next to the source,** which stays as it is, through `create_recipe_variant(...)`: the variant and its version 1 in one transaction, with the caller's rights. The name is the model's, 1 to 4 words; one the recipe already has gets a number ("No eggs 2").
- **Reply:** `{ saved, variant: { id, name, version }, eaters, allergyConflicts, uncheckedAllergies }`; `version` as in `recipe-edit`. On an allergy conflict `variant` is null.
- **Renaming and deleting** are plain table calls under Row Level Security. A variant's versions go with it; planned meals that used it stay in the plan without a recipe. The app never deletes the last variant.
- **Planning a variant:** `meal_plan_entry.recipe_variant_id` already points to a variant; so a planned meal is always one variant ([`meal-plan`](#meal-plan-11)).

### `meal-plan` ([#11](https://github.com/traista-eugen/merinde/issues/11))

`POST /functions/v1/meal-plan`, signed in as above. The code is `supabase/functions/meal-plan/`; migration `20261228130000_meal_plan.sql`.

| Body | Default | |
|------|---------|--|
| `meals` | required | 1–28 of `{ date, meal, replaces }`: the meals to plan, and only those. `replaces` is the id of the entry on screen, or `null` for an empty one |
| `preferFavourites` | `false` | Saved favourites first ([#31](https://github.com/traista-eugen/merinde/issues/31)) |
| `request` | none | A wish in words ("Use spinach and dill") |
| `locale`, `usePantry`, `eaters`, `today` | as in `recipe-generate` | Servings are the number of eaters. All meals of a request are for the same people; the app asks once per group |

- **The model sees** the pantry by expiry date, what is planned already (so it neither repeats a dish nor uses the same food twice) and up to 50 saved recipes, without those that break an eater's allergy. It answers with a saved recipe or a new one per meal. A new one becomes a recipe like any other.
- **Other meals stay as they are.** Entries never change their recipe: a new choice deletes the entry and adds one with a new id. `plan_meals(household_id, meals)` (RPC, runs as the member, one lock per household) replaces a meal only when the entry there is still the one in `replaces`. A cooked meal always stays. So a meal that someone else changed meanwhile keeps theirs and comes back in `kept`, two people planning the same empty days can't make doubles, and a request sent twice changes nothing.
- **Allergies** are checked in code before saving, as below. A meal that breaks one isn't saved and comes back in `blocked`; the others are.
- **Reply:** `{ planned: [{ date, meal, entryId, variantId }], kept: [{ date, meal }], blocked: [{ date, meal, title, allergyConflicts }], eaters, uncheckedAllergies }`. Errors as in `recipe-generate`; then nothing is saved.
- **In the app** (`ios/Merinde/Features/Plan/`): `PlanModel` plans in the background, one job at a time. After any failure except "offline" it loads the plan again, because the answer may have been lost after the save. Picking a saved recipe, Undo and "Add to plan" call `plan_meals` directly. Recipes in the plan are checked again for allergies on the phone, like every saved recipe.
- **What a plan needs** is worked out on the phone (`PlanStock`): meals in order, each counting on what the ones before it leave. Food that expires before the day of the meal doesn't count.
- **Cooked:** "Cooked it" sets `cooked_at` on the next planned meal with that variant; its food isn't needed any more. Undo clears it.

**Allergy check:** before any recipe, variant or plan is saved, code checks its ingredients and steps against the allergies of everyone eating (`supabase/functions/_shared/allergy.ts`). The prompt alone isn't trusted for safety.

- **Ingredients:** flagged by the model's allergen tag or by a Romanian or English keyword in the name; either one is enough. Tags in other spellings count too (`en:milk`, `egg`, `dairy`). Keywords match singular, plural, articled and genitive forms, with or without diacritics ("brânză", "branzeturi", "brânzei").
- **Steps:** keyword only, for allergens no ingredient already flagged ("Serve with grated parmesan"). Two things are excused: words for what the recipe itself makes (aluat, dough, blat, tort, cake, chec, tartă, clătite, plăcintă, prăjitură), and "peste" meaning "over". "pește" is always fish; "peste" is dropped only when the recipe uses diacritics or a number follows ("peste 10 minute"), so in a recipe typed without diacritics it counts as fish.
- **When unsure, it warns:** an unknown "pastă de …" counts as pasta, bare "alune" as peanuts and tree nuts, a composite food as everything it usually contains (clătite: gluten, eggs, milk).
- **Result:** every AI function returns `allergyConflicts` and `uncheckedAllergies`. A dish is safe to save without a warning only when both are empty.
- **Fails safe:** an allergy, or any part of one, that no EU allergen accounts for (the text under "Other", e.g. "kiwi") is still matched by its own words, but always comes back in `uncheckedAllergies`, and the app must tell the cook to check it themselves.
- **Saved recipes** are checked again on the phone (`ios/Merinde/Features/Recipes/AllergyCheck.swift`), because an allergy may have been added since. It uses the allergens stored with each ingredient, which already include the keyword matches, and the member's own words in ingredients and steps. Gap: an EU allergen that only a step names isn't found there. Everyone counts, unless the recipe was asked for some or the cook taps "isn't eating"; that lasts while the app runs.
- **Shopping units:** the `meal-plan` task returns `missing` items in `g`, `kg`, `ml`, `l` or `pc` only, so they fit `shopping_list_item.unit`; the function leaves them out, because the phone works out what is missing. Recipe content may also use `tsp`, `tbsp`, `cup`, `pinch`, `bunch`, `clove` and `slice`.

### Quick-add pantry by text or voice

Story [#8](https://github.com/traista-eugen/merinde/issues/8); flow in [design/flows.md](design/flows.md#4-quick-add-to-the-pantry-by-text-or-voice).

1. **Speech** is turned into text on the phone (on-device); `pantry-parse` only ever sees text, typed or dictated.
2. **`pantry-parse`** (edge function, called as the signed-in user): `POST { household_id, text, locale, today, shopping_list? }`, `today` being the user's local date. With `shopping_list: true` the text is things to buy, so household goods count too; everywhere else what isn't food is left out. The handler checks the user's token and household membership, then runs the `pantry-parse` AI task, then matches each item to the catalogue. It answers `{ items, usage }`; each item is the task's item plus `product: { id, name, default_unit, score } | null`. An item's `action` is `add`, `used`, `thrown_away` or `set` (what is left), see [Corrections](#pantry-corrections). `400` bad input, `401` no valid user, `403` not in that household, `502`/`504` model trouble.
3. **Matching** is `match_products(names text[])`: trigram similarity on names without case, diacritics or punctuation (`private.normalise_name`; Latin, Greek and Cyrillic letters are kept, so "мляко Dobrogea" and "хляб Dobrogea" differ; emoji-only names normalise to nothing and match only an identical name), best product per name if the score is at least 0.5. At most 60 names of 80 characters. It is security definer and writes the household filter itself (shared products plus the caller's own household's), because with row-level security the planner can't use the trigram index: measured as `authenticated` on 30,000 products, 60 names took about 23 s that way and about 0.3 s now. A failed lookup returns the items unmatched, not an error. It doesn't handle plurals or synonyms ("ou" and "ouă" don't match), so the catalogue's names matter; the review screen lets the user pick another product.
4. **Review**, then **`add_pantry_items(household_id, items jsonb)`** (RPC): all or nothing, at most 60 items. Per item it uses the given `product_id`, else finds a product by exact normalised name, else creates one **private to the household** (default unit from the item's unit, even when it has no amount; `pc` if none). Only shared products and the household's own are visible to it, so one household's typed names never reach another's matches. A shared product with the same name wins over a private one. Then it adds the `pantry_item` and a `bought` `pantry_event`. Items with no quantity are stored by level, "have" unless given. The function is security definer and checks membership; names are 1 to 80 characters. Promoting a private product to the shared catalogue is a backend job, not built yet. A private product has no price pooling: `record_price_observations` doesn't check for it yet, so the receipt flow should pass only shared products.
5. **In the app** (`ios/Merinde/Features/Pantry/`): `QuickAddModel` keeps the text and the read items, so a failure or Back loses nothing. Any match with a score under 1 asks "Which one?" with the match preselected. Saving goes through `change_pantry` (below), which calls `add_pantry_items`; after Undo a private product made on the way stays.

### Pantry quantities and expiry

Story [#9](https://github.com/traista-eugen/merinde/issues/9); screens in [design/pantry-plan-list.md](design/pantry-plan-list.md#pantry-tab-root).

- **Every item has an amount** (`quantity` + `unit`, or a rough `level`: have / low / out) and may have `expires_on`; `expiry_estimated` says the date is a guess.
- **Estimates, two sources:** `pantry-parse` estimates from the food when the user states no date. For every other way in (list ticks, receipts, barcodes) and when the model gave none, the trigger `set_pantry_expiry` fills a missing `expires_on` on insert or update from `category_shelf_life` (product category → typical days) and sets `expiry_estimated`. A product with no category, or a category with no row, gets no date and no mark. Products get their category from their name when nobody gave one ([below](#shopping-list)). The backend maintains `category_shelf_life` (members only read it); categories are slugs such as `dairy_fresh`, `meat_fresh`, `eggs`, `dry_goods`.
- **Counted from the day the food came in** (`stocked_at`, UTC), not from today, so clearing the date of an old item can't make a spoiled one look fresh. When food that ran out is back in the same row, by a tick, or by hand at least 6 hours after its last change, `stocked_at` starts again and an estimated date with it; a stated date stays. By hand and sooner, it is more likely a mistaken "Used up" put right, so the old date stays. UTC can be a day behind a phone in Romania just after midnight, which errs on the early side. `pantry-parse` uses the phone's local date.
- **Hand edits:** `edit_pantry_item(item_id, changes jsonb)` (RPC, runs as the member). Keys: `quantity` (≥ 0, with optional `unit`), `unit`, `level` (switches to rough tracking), `expires_on` (a date, which is then a stated date, not an estimate; `null` goes back to the estimate). A change of amount or level adds a `corrected` event (the difference when the unit is unchanged, else the new amount); an expiry-only edit adds none. Unknown keys, bad values, an amount together with a level, and a unit on an item with no amount are `22023`; an item that isn't the caller's household's is `P0002`. A plain `update` of `expires_on` also clears the estimate mark, via the trigger.
- **Sorting and "use soon"** are the app's job, on the phone's local date: order by `expires_on` ascending, items without a date last; **Use soon** is expired or within 2 days ([design](design/pantry-plan-list.md#pantry-tab-root)). Live updates keep every member's list current.
- **In the app:** `PantryModel.edit` shows a change at once and sends it 0.6 s after the last one, so ten taps on the stepper are one `corrected` event; when saving fails the old amount or date comes back with a message.

### Pantry corrections

Story [#32](https://github.com/traista-eugen/merinde/issues/32); migration `20261228110000_pantry_changes.sql`.

- **`change_pantry(household_id, batch_id, changes jsonb)`** (RPC, runs as the member): up to 60 changes, all or nothing. `{ action: "add", … }` as in `add_pantry_items`; `{ action: "used" | "thrown_away", item_id, quantity?, unit? }` takes that much, or all of it without a quantity, never more than there is; `{ action: "set", item_id, quantity, unit }` or `{ …, level }` is a correction. kg/g and l/ml convert; other units are `22023`. Food already gone gets no event, so waste isn't counted twice.
- **Reasons:** every change writes a `pantry_event` with `bought`, `used`, `thrown_away`, `corrected` (or `cooked`), the signed amount, what there was before (`quantity_before`, `unit_before`, `level_before`) and `batch_id`.
- **Retries:** the app makes the batch id and keeps it for a retry. The same id again changes nothing.
- **`undo_pantry_changes(batch_id)`** adds what was taken back to what there is *now*, so what others used meanwhile stays used. A level or another unit goes back only if nobody changed it since. Added items go. The batch's events go too, so undone waste isn't waste. An amount somebody corrected by hand after the batch stays as they set it.
- **Cooking** ([#10](https://github.com/traista-eugen/merinde/issues/10)): `{ action: "cooked", item_id, quantity, unit? }`. The phone works out the amounts (`CookedModel`, from [`RecipeStock`](#ingredient-matching)), shows them, and sends one per food. The function takes them from what there is at that moment, with the rows locked, so two people cooking at once can't overwrite each other or go below zero. Food tracked roughly, deleted meanwhile or now in another kind of unit is left alone and isn't returned.
- **Which food a correction means** is decided on the phone (`PantryMatch`): the same product or name, else names that contain each other's words; several ask "Which one?", soonest to expire first.

### Adding to the shopping list

Stories [#33](https://github.com/traista-eugen/merinde/issues/33) and [#7](https://github.com/traista-eugen/merinde/issues/7); migration `20261228120000_add_to_shopping_list.sql`.

- **`add_to_shopping_list(household_id, items jsonb)`** (RPC, runs as the member): up to 60 `{ name, product_id?, quantity?, unit?, is_food? }`; no quantity means "some".
- **Nothing twice:** a food on the list already (same product or name, not ticked) stays one row. Its amount only goes up, to what is needed, and only when the units convert. A lock per household covers two people tapping at once.
- Returns the rows it added or raised, with the amount now and before. Undo (`POST /v1/list/undo`) deletes the new ones and puts the old amounts back, unless they were ticked or changed since.
- **A whole plan** ([#12](https://github.com/traista-eugen/merinde/issues/12)): because amounts are raised and not added, the phone first adds up what all planned meals still take (`PlanStock.needs`): per food, minus the pantry once, in one unit, rounded to what shops sell only after adding. Amounts nobody can compare, and spoons or cloves alone, become "some". So a second tap changes nothing. What someone wants for other reasons on top has to be raised by hand.
- In the app: `ShoppingListModel` (`ios/Merinde/Features/List/`). It sends a food by the name it has on the list ("Ouă" for "ou"), so it stays one row.

### Shopping list

Story [#13](https://github.com/traista-eugen/merinde/issues/13); migration `20261228140000_shopping_list.sql`; screen in [design/pantry-plan-list.md](design/pantry-plan-list.md#list-tab-root).

- **Adding by hand:** the text goes through `pantry-parse` with `shopping_list: true`, then `add_to_shopping_list`. The product is used only when its name is the same; a close one stays as typed, with no question asked. "Out of milk" puts milk on the list. When it can't be read, "Add as written" splits it at commas.
- **Aisles:** triggers set `shopping_list_item.category` from the product, else from the name, with `private.food_category(name)`: a table of English and Romanian words (`private.food_keyword`), where the longest word that fits wins and what a food is made into ("suc", "conservă") beats what it is made of. The phone maps categories to six aisles (`Aisle`). No fitting word means Other. Products without a category get one the same way.
- **Not food:** `non_food` is a category too. Whoever knows says so with `is_food` (`pantry-parse` does, from [#95](https://github.com/traista-eugen/merinde/issues/95) on), and that beats the words: `false` always gives `non_food`, `true` never.
- **Dates are careful where words aren't:** an aisle that is wrong is a nuisance, a date that is too late is a risk. So when the category was only guessed from the name (`product.category_from_name`), the estimate comes from `private.food_shelf_life(name)`: the shortest among the words that fit, unless the food is frozen or canned. The price: "ciocolată cu lapte" gets a date that is too early.
- **`tick_shopping_items(household_id, ticks jsonb, sent_at, session_id)`** (RPC): the only way to tick or untick; members can't write `checked`, `checked_by` or `checked_at`. Up to 200 `{ item_id, checked, at }`, each answered by itself: `saved`, `outdated`, `gone` or `refused` ([api.md](api.md#shopping-list)), so one bad tick doesn't stop the others. **Per item the last change wins, by when it was made** (`tick_changed_at`), not when it arrived.
- **Wrong clocks:** `at` and `sent_at` are both by the phone's clock, and the backend counts back from its own time by the difference. A clock that is wrong, but the same when tapping and sending, changes nothing. The difference is kept between 0 and 30 days.
- **Two taps on one phone** (same session) are compared by `at` itself: the time counted back has the sending in it, which can take 4 s for the first and 0.2 s for its correction. Not when the phone's clock was set in between (more than 2 minutes off from before).
- **Safe to send twice:** the same tick again changes nothing. If two people tick the same item, the first keeps it.
- **Deleting** is a plain delete. Clear ticked deletes only the rows it showed that are still ticked.
- In the app, `ShoppingListModel` keeps the ticks it hasn't sent apart from the rows it read, and draws them on top. So a refresh never takes back a tick, and there is one path for all of them.
- **Who** ([#29](https://github.com/traista-eugen/merinde/issues/29)): the backend stamps `checked_by` and `created_by`; the phone turns them into names from the household it knows. Rows that are new after a refresh and added by someone else are marked for 5 seconds.
- **Offline** ([#36](https://github.com/traista-eugen/merinde/issues/36)): the phone keeps the household, the list and the unsent ticks (the last one per item) in files (`PhoneStore`: encrypted until the first unlock, not backed up). So the app opens without signal and a tick survives closing it. Unsent ticks go out when the network is back, when the app opens or comes to the front, with the next tick, and every 20 seconds while a shop's weak signal makes requests fail. Signing out erases the files, unsent ticks too. Adding, amounts and removing need internet; the other tabs aren't kept.

### Ticked food in the pantry

Story [#14](https://github.com/traista-eugen/merinde/issues/14); migration `20261228150000_ticks_to_pantry.sql`; all of it in `tick_shopping_items`.

- **A tick adds the food once:** when an item goes from unticked to ticked, `add_pantry_items` adds it with its amount ("have" without one), an estimated expiry and a `bought` event of the member who ticked. Date and event count from when it was ticked, not from when the phone had signal again. Food that is tracked roughly and is "low" or "out" goes back to "have" in its own row instead. A tick sent twice, an older one that arrives late, or two people ticking at once don't change the item, so they add nothing. One lock per household.
- **Not food** (`category` = `non_food`, [above](#shopping-list)): ticked, but not added.
- **Unticking takes back what the tick added, as far as it is still there** (`shopping_list_item.pantry_item_id`):
  - nobody touched it: the pantry item and its event go, as if never ticked;
  - some was used: that stays used; the rest goes to 0 (or "out") with a `corrected` event, so it isn't counted as waste;
  - someone raised the amount: only what the tick brought goes;
  - a rough level the tick had refilled: the level from before comes back;
  - the same rough food is ticked in another row too: it stays until the last of them is unticked;
  - deleted from the pantry, or proven by a receipt: nothing happens.
- **Link for the receipt scan** ([#16](https://github.com/traista-eugen/merinde/issues/16)): the `bought` event has `shopping_list_item_id`, which stays when the list is cleared. Food ticked and not yet on a receipt is `shopping_list_item_id is not null and receipt_line_id is null`, since the last receipt. A line that matches one (same product or name) sets `receipt_line_id` on that event, and may correct the amount, instead of adding a pantry item.
- **In the app:** ticks go to the backend first, then the pantry is read again. Done shopping sends the ticks, then clears the ticked rows; it needs internet, because clearing a row before its tick arrives would lose the food.

### Allergy codes

`member.allergies` is a `text[]`. The app stores **EU allergen codes**, one per selected chip, plus the text typed under "Other". The codes are the 14 allergens of EU Regulation 1169/2011, Annex II, and are also the tags on recipe ingredients.

| Chip ([navigation](design/navigation.md#household-sheet)) | Stored in `member.allergies` |
|------|------|
| Nuts | `nuts` (tree nuts) |
| Peanuts | `peanuts` |
| Gluten | `gluten` |
| Lactose | `milk` |
| Eggs | `eggs` |
| Fish | `fish` |
| Shellfish | `crustaceans` and `molluscs` |
| Soy | `soy` |
| Sesame | `sesame` |
| Celery | `celery` |
| Mustard | `mustard` |
| Other | the member's own text, e.g. `kiwi` (never the word "Other") |

- **Diets** go into `member.diets` in English, as the prompt reads them: `vegetarian`, `vegan`, `pescatarian`, `no pork`, `halal`, `low salt`. They are only in the prompt, not checked in code.
- **In the app:** each member edits only their own (RLS). Every tap is saved at once and checked against the row that comes back; if it isn't stored, the screen goes back to what is and says so. Values the app doesn't know are kept. A text under "Other" that is exactly a chip's or allergen's name is stored as its code.
- **No chip yet:** `sulphites` and `lupin` are valid codes without a chip.
- **Other wordings** still work, as a safety net rather than a contract: the backend maps chip labels and common names by keyword ("Lactose intolerance", "lapte de vacă", "Gluten (celiac)", "shellfish"). "alune" alone counts as both `peanuts` and `nuts`.
- **Several allergies in one text** are split on any punctuation, a dash with a space beside it, new lines, and "și", "sau", "and", "or". Each part is handled on its own: "kiwi și nuci" checks `nuts` and reports "kiwi".
- **Only a name for the allergen fully accounts for an allergy:** the EU codes, the chip and group names, and the allergen's own foods ("lapte", "ou", "grâu", "pește", "alune"). A food that merely contains an allergen, or usually does ("chocolate", "dates", "brânză", "clătite"), adds that allergen and is also kept as an allergy of its own: matched by its own word and reported in `uncheckedAllergies`. So "chocolate" checks `milk`, still matches "chocolate" in a recipe, and is reported.
- **Anything unmapped** is treated as free text and reported in `uncheckedAllergies`. An allergy counts as fully checked only when every word of it names an EU allergen or is a grammar word (articles, prepositions, "allergy", "intolerance", "alergie"). Food-group words such as "fructe" or "seeds" are matched and reported like any other.

### Limits of the allergy check

- **The keyword list is a backstop** next to the model's own allergen tags. It can't be complete: a food with no keyword and a wrong or missing tag passes.
- **What the check guarantees:** it never silently ignores an allergy it couldn't map. Every such allergy, or part of one, is in `uncheckedAllergies`.
- **It prefers a false warning to a miss:** composite foods are tagged with what they usually contain, and steps warn on words like "toast" or "pâine" even when the recipe's own version is free of the allergen.
- **Known gap:** if ingredient names use diacritics but the steps don't, "peste" in a step is read as "over", not fish.
- **The cook still reads labels.** The app says so next to the allergy list.

## Data model

Migrations live in `server/migrations/`; the tests that prove the access rules are in `server/tests/database/`. The app still runs on the older copy in `supabase/`; change only `server/`.

**Shared by everyone:**

| Entity | Key fields |
|--------|------------|
| `product` | canonical name, category, default unit, barcode, nutrition, allergen tags |
| `shop` | chain, branch, country, currency |
| `product_alias` | shop chain + raw receipt text → product |
| `price_observation` | product, shop, price paid and regular price, loyalty card needed, price per kg / litre / piece, currency, purchase date (no household link, and no timestamp that would group one receipt's rows) |

**Private to a household:**

| Entity | Key fields |
|--------|------------|
| `household`, `member`, `invite` | who belongs to which household (owner or member); 8-character invite code, valid 48 hours and for 5 people; each member's diets and allergies; demo flag (demo households never feed pooled prices) |
| `pantry_item` | product, quantity and unit (or rough level: have / low / out), expires_on, whether the expiry is estimated, when the food came in |
| `category_shelf_life` | product category → typical shelf life in days, for expiry estimates; read-only for members |
| `pantry_event` | item, product, change, amount before, reason (bought, cooked, used, thrown away, corrected), batch (for Undo), list item it was ticked as, receipt line, member, time; feeds waste stats |
| `recipe` → `recipe_variant` → `recipe_version` | recipe title, cover colour; variant name ("Original", "No eggs") and favourite flag; version content (servings, ingredients, steps) and change note |
| `meal_plan_entry` | date, meal (one entry each), recipe variant, servings, eaters (none = everyone), cooked_at |
| `shopping_list_item` | name, product (once matched), category, whether it is food (when someone said), quantity, checked, checked_by, checked_at, when the tick last changed (by our clock, and by which phone's clock and session), the pantry item the tick made |
| `receipt` → `receipt_line` | shop, date, total, currency, photo, when its prices were recorded; line: raw text, product, quantity, unit, unit price, discount, loyalty-card discount |
| `ai_usage` | function, provider, model, whether the answer was usable, duration, prompt and completion tokens per AI call; household when known. Members can't read the provider, model, result or duration |

- **Units:** `g`, `kg`, `ml`, `l`, `pc`. Money columns sit next to a currency code.
- **Receipt photos:** private Storage bucket `receipts`, one folder per household (`<household_id>/<file>`).
- **Live updates:** changes to `pantry_item`, `shopping_list_item`, `meal_plan_entry`, `member` and `recipe` (with its variants and versions), deletes included, send a `NOTIFY` with the table and the household ([backend.md](backend.md#live-updates)). The app's Supabase copy uses Realtime.

**Price comparison** is a query over `price_observation`: the latest unit price per product per shop, in the same currency, summed over the current shopping list. Money is always stored with its currency (RON first, EUR later).

### Access rules (enforced in Postgres)

| Who | Can |
|-----|-----|
| Anon | Nothing |
| Signed-in user | Read the shared catalogue; read and write their own household's rows. Each history row (`pantry_event`, `recipe_version`) can be added and deleted but not edited |
| Household owner | Also rename the household, create and revoke invites |
| Backend (service role) | Everything, except adding prices directly |

- **Households:** created and joined only through RPCs. `create_household(name)` makes the caller the owner; `create_invite()` (owner only) returns a code; `join_household(code)` joins with it. A user belongs to one household (unique `member.user_id`). A code works for 48 hours and for 5 people; owners revoke one by deleting it. Errors: `23505` already in a household, `P0002` invalid, used-up or expired code, `42501` not allowed.
- **No cross-household links:** every household table has `household_id`, and links between them are composite foreign keys on `(id, household_id)`.
- **Pooled prices:** only the backend's `record_price_observations(receipt_id, prices)` adds them. It copies the receipt's shop, date and the shop's currency, keeps no link back, and adds nothing for a demo household. A receipt feeds the pool once (`receipt.prices_recorded_at`, which only the backend writes), so a retried parse adds nothing. The app never writes prices, and reads them column by column: the grant leaves out system columns such as `xmin` and `ctid`, which would group one receipt's rows.
- **Trusted stamps:** for a signed-in user, triggers set `created_by`, `pantry_event.user_id`, `checked_by` and `checked_at` from the session, whatever the app sends, and later edits can't change them. The backend may set them.
- **Receipt photo paths:** `receipt.photo_path` must sit in the household's own folder and use plain names only (letters, digits, `_`, `-`, `.`; a check constraint), because the backend reads photos with the service role.
- **Saving a recipe:** `create_recipe(household, title, cover, content, note)` (members only, runs with their rights) adds the recipe, an "Original" variant and version 1 together, so a failure leaves nothing half-saved.
- **Catalogue writes** (new products, aliases from corrections) go through the backend. Members never insert products. What they type goes into a **household-private product** (`product.household_id` set, readable only by that household), made by `add_pantry_items()` ([Quick-add](#quick-add-pantry-by-text-or-voice)); the shared catalogue (`household_id` null) only grows through the backend.

## Ingredient matching

The same food shows up as "2 cloves garlic" (recipe), "GARL 250G" (receipt) and "garlic" (pantry).

1. Every recipe ingredient, pantry item, list item and receipt line points to a `product`.
2. Receipt lines are looked up in `product_alias` for that shop chain first; only unknown lines go to the AI.
3. The AI gets candidate products from the shared catalogue and must pick one or propose a new one.
4. Units convert through a small table (g/kg, ml/l, pieces), plus per-product rules where needed (1 clove of garlic ≈ 5 g).
   - In the app: `KitchenMeasure` (spoons and cups, and grams per piece, clove, slice or ml of common foods, by their English and Romanian names). Prepared foods (tomato paste, garlic powder) get no rule.
   - Units nobody can compare ("1 can" against 400 g) count as have, with "You have 400 g", and cooking subtracts nothing.
5. When a user corrects a wrong match, it's saved as an alias, so every household benefits.

**Have / not enough / missing** ([#7](https://github.com/traista-eugen/merinde/issues/7)) is worked out on the phone, from the pantry it already has (`RecipeStock`):

- Same product, or same name without case, diacritics and plurals. A looser match ("oil" and "Sunflower oil") only counts for food tracked roughly, which cooking never subtracts from: "milk" must not use up the coconut milk.
- Several rows of one food add up, soonest to expire first. Two ingredients that need the same food share it.
- Within 2% is enough.

## External services

- AI providers: addresses in `supabase/functions/_shared/ai/providers.ts`
- Open Food Facts: barcode lookup and nutrition
