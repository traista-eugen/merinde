# Architecture

_Draft, 2026-10-28._

## Tech stack

| Layer | Choice | Status |
|-------|--------|--------|
| iOS app | Swift, SwiftUI; ships first | decided ([0002](decisions/0002-native-mobile-apps.md)) |
| Android app | Kotlin, Jetpack Compose; after the hackathon | decided ([0002](decisions/0002-native-mobile-apps.md)) |
| Backend | Our own: one Go program with Postgres, on a small EU server; plan in [backend.md](backend.md) | decided ([0010](decisions/0010-own-go-backend.md)); built |
| AI | Anthropic, OpenAI, Gemini or Meta, chosen on the admin website, called only from the backend; details in [ai-models.md](ai-models.md#gateway) | decided ([0008](decisions/0008-ai-providers.md)) |
| Barcode scanning | On device: Apple VisionKit, Google ML Kit | proposed |
| Product and nutrition data | Open Food Facts API | decided ([#24](https://github.com/traista-eugen/merinde/issues/24)) |
| Voice input | On-device speech-to-text, then the same text parser as typed input | proposed |
| Reminders | Local notifications, scheduled on the phone ([below](#ios-app)); push from a scheduled job in the backend can come once there is a paid Apple account ([#25](https://github.com/traista-eugen/merinde/issues/25)) | built |

> The app runs on `server/`: how it works is in [backend.md](backend.md), what the app sends in [api.md](api.md), and how to put it on a server in [server.md](server.md).

## Repo layout

```
ios/         SwiftUI app
android/     Kotlin / Compose app
server/      our Go backend with the admin website: program, migrations, access rule tests
docs/        product and technical docs
```

## iOS app

Details and run instructions: [ios/README.md](../ios/README.md).

- SwiftUI, iOS 17 or newer, iPhone only. Folder-synced Xcode project, so parallel branches don't collide on `project.pbxproj`.
- Talks JSON with our server through `APIClient` in `ios/Merinde/API/`, without any package. The app holds only the server's address, from the git-ignored `ios/Config/Local.xcconfig`, and never a key.
- Sign in with Apple or email and password ([Auth](#auth)). The UI talks to an `AuthService` protocol, so logic is unit-tested without the network.
- **Nothing is lost or done twice:** changes carry an id made on the phone, so the same request can be sent again after a lost answer. Only a refusal with one of the server's codes is final.
- Five tabs in the order of [decision 0007](decisions/0007-navigation.md); each tab root lives in `ios/Merinde/Features/<Tab>/`.
- Households ([#2](https://github.com/traista-eugen/merinde/issues/2)), in `ios/Merinde/Household/`: after sign-in the app reads the user's household. With none, the setup screen offers Create (name it) or Join (code); with one, the tabs open. The Household sheet (button at the top left of every tab) lists members and, for the owner, shows the invite code with a share button. The UI talks to a `HouseholdService` protocol; the server's refusals map to `HouseholdError` by code.
- Recipes ([#3](https://github.com/traista-eugen/merinde/issues/3)), in `ios/Merinde/Features/Recipes/`: `POST /v1/ai/recipes` writes and saves; `GET /v1/recipes` gives each variant's newest version with its allergy checks. A request runs in `RecipesModel`, not in a screen, so leaving the recipe keeps it going and a toast offers it when it's done. It doesn't survive closing the app, but a recipe the backend saved is in the list on the next load. Stop reaches the server; if the recipe was saved just before, the app reloads and shows it.
- Recipe history ([#6](https://github.com/traista-eugen/merinde/issues/6)): the server copies the old version's content under the next number, so fields this app doesn't know survive. The app names the version it shows as current; if someone was faster, it says so. Notes written by the app or the backend are stored in English (`Restored version 2`, `Written from "…"`) and shown in the reader's language (`ChangeNote`).
- Step times ([#110](https://github.com/traista-eugen/merinde/issues/110)), in `StepTimes.swift`: the total shown anywhere is `RecipeVersion.totalMinutes`, from the step times when there are any. "Add step times" runs in `RecipesModel`. Its answer can be an older version than the one on screen by then: the app compares `number` and takes only the times.
- Pantry ([#8](https://github.com/traista-eugen/merinde/issues/8)), in `ios/Merinde/Features/Pantry/`: read with `GET /v1/pantry`; sections are worked out on the phone.
- Live updates ([#13](https://github.com/traista-eugen/merinde/issues/13)), in `ios/Merinde/Shared/LiveUpdates.swift`: while the app is open, it listens to `GET /v1/live` for the household's list, pantry, plan, recipes, members and usual meal times. An event only says which of them changed; the app then reads it again, once per 250 ms. On every (re)connection it reads all of them, so nothing missed offline or in the background matters.
- Expiry reminders ([#39](https://github.com/traista-eugen/merinde/issues/39)), in `ios/Merinde/Features/Reminders/`: `ReminderPlan` turns the pantry and the member's settings into at most two notifications a day for 14 days; `RemindersModel` replaces the pending ones when the pantry loads or changes. Signing out or leaving the household removes them, also those that show already. Each carries the member's id, and a tap for anyone else does nothing. Settings are kept per member on the phone (`UserDefaults`). Known limit: if someone else uses the spinach, this phone still reminds until the app is opened there; the Use soon screen reloads the pantry, so it is right by then.
- Ready by ([#111](https://github.com/traista-eugen/merinde/issues/111)): `ReadyBy.swift` works out the start from the meal's time, the household's usual one and the recipe; nothing of it is stored. `StartReminders` turns the meals this person cooks into notifications, 21 at most, again whenever the plan, a recipe or the usual times change. The same limit holds: another phone finds out when Merinde is opened on it.
- Portions and the calorie goal ([#60](https://github.com/traista-eugen/merinde/issues/60), [#132](https://github.com/traista-eugen/merinde/issues/132)): the server works out everyone's part, and the app shows it. `Portions.swift` shares out a dish; `CalorieGoalModel` (`ios/Merinde/Features/Calories/`) keeps the goal in memory only, so it is gone on signing out. Calories of a part are worked out on the phone, for the person signed in only. Parts hang on members and recipes, so those live events read the plan again too, and a plan event also reads the goal (it may be from another phone of theirs).
- Photos ([#117](https://github.com/traista-eugen/merinde/issues/117)), in `ios/Merinde/Shared/Photos/`: `PhotosModel` keeps what waits on the phone and sends it one at a time; screens ask it which photo a recipe shows. `PhotoJPEG` turns any picture into the JPEG the server takes. Rules: [recipe-photos.md](recipe-photos.md#on-the-phone).
- Dictation, in `ios/Merinde/Shared/Dictation/`: on the phone only, never through Apple's servers. iOS 26 and newer use `DictationTranscriber`, which knows Romanian (iOS downloads the language the first time). iOS 17 and 18 use `SFSpeechRecognizer` in on-device mode, which has no Romanian; there the app points to the keyboard's own microphone.
- **Invite link:** `merinde://join?code=ABCDEFGH` (custom URL scheme `merinde`). It opens the setup screen with the code filled in; the person still taps Join. The share text carries the link and the code, since some apps don't make custom-scheme links tappable. A web link that also works without the app needs a domain and universal links; add it once there is a domain (the scheme keeps working).

## Components

```mermaid
flowchart LR
    iOS[iOS app] --> Go
    Android[Android app] --> Go
    Admin[Admin website] --> Go
    subgraph Server[One small server]
        Go[merinde, our Go program] --> DB[(Postgres + RLS)]
        Go --> Files[Photos]
    end
    Go -->|"text and images"| AI["Anthropic, OpenAI, Gemini, Meta"]
    iOS -->|"barcode lookup"| OFF[Open Food Facts]
    Android -->|"barcode lookup"| OFF
```

- **Thin apps:** AI calls, ingredient matching and price maths live on the backend, so each is built once and both platforms behave the same.
- **Household privacy:** household data (pantry, plans, lists, recipes, receipts) is only visible to that household's members, enforced by Row Level Security.
- **Shared catalogue:** products, shops, aliases and anonymous price observations are shared by everyone ([0005](decisions/0005-pooled-price-data.md)).
- **Live sharing:** one long HTTP answer tells every member's phone what changed ([backend.md](backend.md#live-updates)).

## Auth

On our server: rules, addresses and limits are in [backend.md](backend.md#accounts), the code in `server/internal/auth/` and `ios/Merinde/Auth/`.

| Topic | How it works |
|-------|--------------|
| Email and password | At least 8 characters (the app and the server agree) |
| Sign in with Apple | Native only: the app sends a SHA-256 nonce to Apple, then Apple's token and the raw nonce to the server. No web flow, so no Apple client secret or redirect URL |
| Session | One token, in the iPhone's Keychain. When the server ends it, unsent ticks stay for the same person |
| New accounts | Closed: `merinde user add <email>`. The app hides sign-up, and Apple without an account is refused (`sign_up_closed`). Opening it needs confirmation emails ([#52](https://github.com/traista-eugen/merinde/issues/52)) |

- **Accounts don't need an email.** Apple may return a "Hide My Email" relay address or none. The name is kept per household (`member.display_name`) and is null until the person enters one.
- **An email counts only when it's confirmed.** Apple and password sign-ins with the same address become one account, which is only safe if the password account's address was confirmed. `merinde user add` counts as confirming.

### Before Sign in with Apple works

Needs the paid Apple Developer Program ([#25](https://github.com/traista-eugen/merinde/issues/25)); until then email sign-in works and the Apple button fails with a message.

1. In Apple's developer portal, the App ID needs the Sign in with Apple capability (the app's entitlement is in `ios/`).
2. If the bundle ID isn't `app.merinde.ios`, set `MERINDE_APPLE_AUDIENCE` on the server ([settings](../server/README.md#settings)).
3. Try it on a real iPhone: Apple sign-in, email sign-in, force-quit and reopen (still signed in), sign out.

## Web admin

A website where the admin sets the AI providers for all users ([0008](decisions/0008-ai-providers.md), [0009](decisions/0009-web-admin.md), [0011](decisions/0011-admin-sign-in-and-keys.md)). It is part of the Go program: sign-in, sessions and headers are in [backend.md](backend.md#admin-website), how to try it in [server/README.md](../server/README.md#with-ai-and-the-admin-website-all-made-up).

| Table | What it holds | Who can read it |
|-------|---------------|-----------------|
| `app_admin` | User ids of the admins; rows added only by `merinde admin add` | Nobody through the API |
| `ai_provider` | Per provider: place in the order (1 = primary, null = off), model, encrypted key, last 4 characters, last tests | Admin through the website, except the key |
| `ai_task_provider` | Optional provider for one task | Admin through the website |
| `ai_setting_history` | Every change: who, when, from, to; never a key | Admin through the website |

- **Changing the order** is one transaction under a lock, so there is always exactly one primary. A page that shows an old order gets a 409 and reloads. A change works from the next AI request on.
- **Tests:** a key is tried with one minimal call before it's saved, and again before its provider is turned on or made primary (unless it passed in the last 10 minutes). "Test on sample data" runs a recipe, a 3-day plan, a dinner with a separate dish, a pantry list, a made-up receipt, a made-up label and the nutrition of 4 foods, each with the 72 s a primary with a backup gets.
- **After a change** the page never says "not saved" unless the backend said so: when the answer is lost or unclear it loads the settings again and says what to check.
- **Gemini** needs the age rule confirmed before it's turned on; saving its key isn't enough.

## AI functions

Each task calls the [AI gateway](ai-models.md#gateway), gets JSON checked against a schema, and answers in the app's `locale` ([0006](decisions/0006-app-languages.md)). Bodies, answers and errors: [api.md](api.md#ai). Paying once, limits and hanging up: [backend.md](backend.md#ai-requests).

| Task | Address | Input | Output |
|------|---------|-------|--------|
| `recipe-generate` | `POST /v1/ai/recipes` | request, pantry, eaters' diets and allergies | new recipe, with a cover colour 1–6 ([design](design/design-system.md#recipe-covers)) |
| `recipe-edit` | `POST /v1/ai/edits` | current version, change | next version of the same variant |
| `recipe-variant` | `POST /v1/ai/variants` | current version, missing items or wanted change | new variant |
| `recipe-times` | `POST /v1/ai/step-times` | a version saved without step times | a time for each of its steps, on the same version |
| `nutrition-estimate` | `POST /v1/ai/nutrition` | names of foods nobody has estimated yet, the units they are measured in | values per 100 g and weights of each, kept for the household ([rules](nutrition.md)) |
| `meal-plan` | `POST /v1/ai/plan` | the meals to plan, pantry, saved recipes, eaters, who eats separately | those meals in the plan, with saved or new recipes |
| `pantry-parse` | `POST /v1/ai/list` | typed or transcribed text | items with quantity, unit, estimated expiry |
| `receipt-parse` | `POST /v1/ai/receipts` | receipt photos, up to 300 products to choose from | shop, date, total, lines with their products; nothing is saved ([Receipts](#receipts)) |
| `label-read` | none yet | label photos | expiry date, nutrition |

- **The backend loads the context, not the app:** household, diets, allergies and pantry, as the user, under Row Level Security. So the app can't leave an allergy out. Food that is used up or past its date isn't offered, in any task; an estimated date counts like a stated one, as it does in the pantry and the plan.
- **Recipes** ([#3](https://github.com/traista-eugen/merinde/issues/3)) are saved as "Original", version 1, in one transaction.
- **Edits** ([#4](https://github.com/traista-eugen/merinde/issues/4)) make a new version, never an overwrite, and only of what is on screen. No chat history is sent or kept. Undo is the history's restore of the version from before ([#6](https://github.com/traista-eugen/merinde/issues/6)).
- **Variants** ([#5](https://github.com/traista-eugen/merinde/issues/5)) are saved next to the source, which stays as it is. The name is the model's; one the recipe already has gets a number ("No eggs 2").
- **Step times** ([#110](https://github.com/traista-eugen/merinde/issues/110), [plan](cooking-times.md#1-step-times)): every task that writes a recipe gives one object per step. The server keeps the texts in `content.steps`, which is what the allergy check reads, and the rest in `step_times`. Code works out the total and hands-on minutes (`tasks.Schedule`).
- **Plans** ([#11](https://github.com/traista-eugen/merinde/issues/11)):
  - The model sees the pantry by expiry date, what is planned already, and up to 50 saved recipes, without those that break an eater's allergy.
  - Only the meals that were asked for change, and only while the entry there is still the one on screen. A cooked meal always stays, and isn't sent to the model again.
  - A meal that breaks an allergy isn't saved; the others are.
  - **Separate food** ([#133](https://github.com/traista-eugen/merinde/issues/133), [rules](portions.md#what-the-ai-gets)): a dish for each group who eats together, in one answer. The shared dish changed for someone is a variant of its recipe; when that one is a saved recipe, `recipe-variant` writes the change in a second request. Such a meal is saved whole or not at all.
- **In the app until part 4** (`ios/Merinde/`), against the old functions ([contract](ios-backend-contract.md)):
  - After any failure except "offline" it loads the recipes or the plan again, because the answer may have been lost after the save.
  - What a plan needs is worked out on the phone (`PlanStock`): meals in order, each counting on what the ones before it leave. Food that expires before the day of the meal doesn't count; when that date is only an estimate and still ahead, it does, and the meal says "May go off before Friday: chicken". Meals that are cooked or over need nothing.
  - "Cooked it" sets `cooked_at` on [the dish it was opened from, or today's](design/recipes.md#cooked-it-sheet-medium), never on one of a later day. Undo clears it.
- **Shopping units:** a plan's missing items are in `g`, `kg`, `ml`, `l` or `pc` only, to fit the shopping list. Recipes may also use `tsp`, `tbsp`, `cup`, `pinch`, `bunch`, `clove` and `slice`.

### Allergy check

Code checks ingredients and steps against the allergies of everyone eating, before anything is saved and again whenever a recipe is read (`server/internal/allergy`). The prompt alone isn't trusted for safety.

- **Ingredients:** flagged by the model's allergen tag or by a Romanian or English keyword in the name; either one is enough. Tags are stored with the recipe, and other spellings count too (`en:milk`, `egg`, `dairy`). The tags of the pantry product (`product.allergens`) join those of the ingredient that uses it. Keywords match singular, plural, articled and genitive forms, with or without diacritics ("brânză", "branzeturi", "brânzei").
- **Edits and variants keep the tags,** also when an ingredient gets another name. It is the same one when the model says so (`from_ref`), by its name or by its product, and then it keeps all of them, whatever the new name says. Only a replacement drops one: the model lists the old ingredient in `removed`, and the new one is something else or says it is without ("paste" → "paste fără gluten"). In any other case the allergen goes into `unsure_allergens` of this and every later version, and is `unchecked` for whoever can't have it: the old one went away without a word, or shares a word with a new or renamed one ("sos de soia" → "sos pentru wok"). The AI plan doesn't offer them that recipe.
- **Excuses are two short lists; anything unusual warns.** Never for a tag or another allergen ("unt de migdale" is nuts).
  - "Fără X" / "X-free" (`freefrom.go`): X is one plain word for the allergen and nothing narrows it. "Paste fără gluten" passes; "brânză fără lapte de vacă" and "iaurt fără lapte praf" warn. For gluten, what the food is made of may stand in between: "tăiței din hrișcă fără gluten", "paste din făină de orez fără gluten", but not oats or wheat. In a step it reaches two words, or the one word before "din hrișcă", and "fără/without" counts only for gluten.
  - Look-alikes (`lookalikes.go`): whole phrases that are sure, such as "lapte de cocos", "rice noodles", "unt vegan". "Smântână vegetală" and "frișcă vegetală" count as milk, since many have milk protein, unless the plant is named: "smântână vegetală de soia" is only soy. Cheese is stricter, because imitations often have casein: "brânză vegetală" and "plant-based cheese" pass only when made of soy, almonds, cashews or macadamias, "cașcaval vegetal" never. Kitchen tools and phrases such as "to a smooth paste" count only in steps.
  - A choice ("sau", "or", "ori", "/", "normale", "regular") or "non" cancels both. In a step it doesn't when it clearly isn't between foods ("de două ori", "să fie", "3 or 4 minutes", "sau peste noapte", "a pan or wok"). "Fără gluten pentru Ana" excuses nothing: the others get the normal kind. In a name a list ("și", "&") cancels look-alikes. Lactose-free milk is milk.
- **Steps:** keyword only, for allergens no ingredient already flagged ("Serve with grated parmesan"). Excused: words for what the recipe itself makes (aluat, dough, tort, clătite, meatballs, stuffing…), kitchen tools and ordinary words ("muffin tin", "until creamy", "wrap in foil", "mărimea unei nuci"), and "peste" meaning "over". "pește" is always fish; "peste" is dropped only when the recipe uses diacritics or a number or "noapte" follows ("peste 10 minute"), so in a recipe typed without diacritics it counts as fish.
- **When unsure, it warns:** an unknown "pastă de …" counts as pasta, bare "alune" as peanuts and tree nuts, a composite food as everything it usually contains (clătite: gluten, eggs, milk).
- **Result:** `checks` with `conflicts` and `unchecked` per member ([api.md](api.md#allergies)). A dish is safe to show without a warning only when both are empty.
- **Fails safe:** an allergy, or any part of one, that no EU allergen accounts for (the text under "Other", e.g. "kiwi") is still matched by its own words, but always comes back in `unchecked`, and the app must tell the cook to check it themselves.
- **Saved recipes** are checked for the whole household each time they are read, because an allergy may have been added since. The app has no rules of its own.
- **An AI answer that comes again** has the allergy checks from back then, so the app reads the recipes first and keeps their checks. When it can't, "Allergy warnings may be out of date" shows.
- **Who is checked:** everyone but those left out by name ("Mihai isn't eating", or unticked under "Who's eating"). The app and a planned meal keep who was left out, not who eats. So someone who joins at any moment counts, also while the AI writes a plan: the server works out who eats again when it saves.
- **Who eats a planned meal** is worked out when it is read: the members minus `left_out` ([#128](https://github.com/traista-eugen/merinde/issues/128)) and minus those with an [own dish](portions.md#6-separate-food-for-some-of-you) ([#133](https://github.com/traista-eugen/merinde/issues/133)). Its row, "Plan this meal again" and Pick a recipe all go by that, and so does its recipe while it is open from the plan. The app reads the plan again when someone joins or leaves, and until then a leave makes everyone count. When in doubt someone counts:
  - Who left the household and came back counts, as nobody asked about them again.
  - When everyone it was for has left, it is for everyone, also after someone else joins.
  - A cooked meal stays with those who were members when it was cooked.
  - Meals from before `left_out`: only who was a member when it was planned, and not among its eaters, is left out.
- **A saved recipe added to the plan by hand:** the app reads the household first, and the recipes when someone's allergies changed, and saves nothing when it can't. If that brings a new warning, it asks "Plan it anyway?" before saving. The app also reads the household again when a meal is for someone it doesn't know.

### A long plan comes in parts

Issue [#147](https://github.com/traista-eugen/merinde/issues/147); in the app, `PlanJob` and `PlanModel.run`.

- **Whole days, at most 8 dishes** (own ones count) and 7 days in one request. A day with more goes alone. 7 days of lunch and dinner: 4 days, then 3.
- **One after the other, the first days first,** so the server tells the AI what is planned already and what that uses. After each answer the app reads the plan, and those days show.
- **A part that fails ends it:** nothing more is asked or paid for. What came before stays, "Try again" repeats that request with its id and goes on. Stop gives up only the one that is running.
- **The days that weren't reached wait** when another meal is planned meanwhile, without the meals planned then. A request that broke off isn't stopped for it: the server may still finish it, and "Try again" gets its answer. What the AI refused isn't asked for again, only the rest.
- **Food from Use soon** goes with the first part only, else the later days would plan it again. "Try again" for a meal the AI left out asks for the food that no other dish of the plan uses by then.
- **"Plan everything again":** until their part comes, the old meals of the later days count as planned for the AI, with the food they use. Each part names the recipes that all parts replace ([`replaced_variants`](api.md#ai)), else the later days could bring back what the first ones just replaced.
- **Only the app knows the parts.** When iOS ends it during one, that part is saved, but the later days are never asked for.

### Quick-add pantry by text or voice

Story [#8](https://github.com/traista-eugen/merinde/issues/8); flow in [design/flows.md](design/flows.md#4-quick-add-to-the-pantry-by-text-or-voice).

1. **Speech** is turned into text on the phone (on-device); `pantry-parse` only ever sees text, typed or dictated.
2. **`POST /v1/ai/list`** runs the `pantry-parse` task on the text, then matches each item to the catalogue. With `shopping` the text is things to buy, so household goods count too, marked `is_food: false`; otherwise what isn't food is left out. An item's `action` is `add`, `used`, `thrown_away` or `set` (what is left), see [Corrections](#pantry-corrections).
3. **Matching** is `match_products(names text[])`: trigram similarity on names without case, diacritics or punctuation (`private.normalise_name`; Latin, Greek and Cyrillic letters are kept, so "мляко Dobrogea" and "хляб Dobrogea" differ; emoji-only names normalise to nothing and match only an identical name), best product per name if the score is at least 0.5. At most 60 names of 80 characters. It is security definer and writes the household filter itself (shared products plus the caller's own household's), because with row-level security the planner can't use the trigram index: measured as `authenticated` on 30,000 products, 60 names took about 23 s that way and about 0.3 s now. A failed lookup returns the items unmatched, not an error. It doesn't handle plurals or synonyms ("ou" and "ouă" don't match), so the catalogue's names matter; the review screen lets the user pick another product.
4. **Review**, then **`add_pantry_items(household_id, items jsonb)`** (RPC): all or nothing, at most 60 items. Per item it uses the given `product_id`, else finds a product by exact normalised name, else creates one **private to the household** (default unit from the item's unit, even when it has no amount; `pc` if none). Only shared products and the household's own are visible to it, so one household's typed names never reach another's matches. A shared product with the same name wins over a private one. Then it adds the `pantry_item` and a `bought` `pantry_event`. Items with no quantity are stored by level, "have" unless given. The function is security definer and checks membership; names are 1 to 80 characters. Promoting a private product to the shared catalogue is a backend job, not built yet. A private product has no price pooling: `record_price_observations` doesn't check for it yet, so the receipt flow should pass only shared products.
5. **In the app** (`ios/Merinde/Features/Pantry/`): `QuickAddModel` keeps the text and the read items, so a failure or Back loses nothing. After a lost answer the same batch is sent again; after an edit, or on leaving, it is taken back first (also in Cooked it). Any match with a score under 1 asks "Which one?" with the match preselected. Saving goes through `change_pantry` (below), which calls `add_pantry_items`; after Undo a private product made on the way stays.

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
- In the app: `ShoppingListModel` (`ios/Merinde/Features/List/`). It sends a food by the name it has on the list ("Ouă" for "ou"), so it stays one row. Adding and Undo go in parts of 60, Undo from the last part; after a failure only what is left is sent again.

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
- In the app, `ShoppingListModel` keeps the ticks it hasn't sent apart from the rows it read, and draws them on top. So a refresh never takes back a tick, and there is one path for all of them. A change that fails takes back only itself.
- **Two reads at once:** an answer never replaces one that was asked for later (`LoadOrder`; also household, pantry, recipes and plan).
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
- **Link for the receipt scan** ([#16](https://github.com/traista-eugen/merinde/issues/16)): the `bought` event has `shopping_list_item_id`, which stays when the list is cleared. Food ticked and not yet on a receipt is `shopping_list_item_id is not null and receipt_line_id is null`, since the last receipt. A line that matches one (what a person pointed at, or the same product or name, ticked from the day before to two days after; the reading also tries the plain name: "Lapte" for the product "Lapte Zuzu") sets `receipt_line_id` on that event instead of adding a pantry item, and `receipt_line.pantry_event_id` names the event: several lines can be one purchase. Together they correct the amount if nobody touched the food, unless they only say "2 pieces" of what was ticked as 2 l. A tick that comes after the receipt, for a row of the same product or name that was on the list before it, adds nothing either. A line with `receipt_line.not_ticked` ("It isn't that one") is never linked, on either side, and is more food.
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

- **Diets** go into `member.diets` in English, as the prompt reads them: `vegetarian`, `vegan`, `pescatarian`, `no pork`, `halal`, `low salt`, `low saturated fat`, `low glycemic index`. They are only in the prompt, not checked in code. What the last two mean is spelled out there (`dietRules`), only when someone eating has them, and always below other diets and allergies.
- **In the app:** each member edits only their own (RLS). Every tap is saved at once and checked against the row that comes back; if it isn't stored, the screen goes back to what is and says so. Values the app doesn't know are kept. A text under "Other" that is exactly a chip's or allergen's name is stored as its code.
- **No chip yet:** `sulphites` and `lupin` are valid codes without a chip.
- **Other wordings** still work, as a safety net rather than a contract: the backend maps chip labels and common names by keyword ("Lactose intolerance", "lapte de vacă", "Gluten (celiac)", "shellfish"). "alune" alone counts as both `peanuts` and `nuts`.
- **Several allergies in one text** are split on any punctuation, emoji, a dash with a space beside it, new lines, and "și", "sau", "and", "or". Each part is handled on its own: "kiwi și nuci" checks `nuts` and reports "kiwi".
- **Only a name for the allergen fully accounts for an allergy:** the EU codes, the chip and group names, and the allergen's own foods ("lapte", "ou", "grâu", "pește", "alune"). A food that merely contains an allergen, or usually does ("chocolate", "dates", "brânză", "clătite"), adds that allergen and is also kept as an allergy of its own: matched by its own word and reported in `unchecked`. So "chocolate" checks `milk`, still matches "chocolate" in a recipe, and is reported.
- **Emoji** count: 🥜 🥚 🥛 🐟 🦐 and other clear ones as the food, less clear ones (🧀, 🍞) as the food and `unchecked`, the rest only as `unchecked`.
- **Anything unmapped** is treated as free text and reported in `unchecked`. An allergy counts as fully checked only when every word of it names an EU allergen or is a grammar word (articles, prepositions, "allergy", "intolerance", "alergie"). Food-group words such as "fructe" or "seeds" are matched and reported like any other.

### Limits of the allergy check

- **The keyword list is a backstop** next to the model's own allergen tags. It can't be complete: a food with no keyword and a wrong or missing tag passes.
- **What the check guarantees:** it never silently ignores an allergy it couldn't map. Every such allergy, or part of one, is in `unchecked`.
- **It prefers a false warning to a miss:** composite foods are tagged with what they usually contain, and steps warn on words like "toast" or "pâine" even when the recipe's own version is free of the allergen.
- **A step must use the full name:** "add the milk" warns even when the only milk is almond milk, so the prompts ask for "almond milk" in every step.
- **Safe foods that warn on purpose,** because the shop has both kinds or the text isn't plain: "coconut yogurt", "tăiței de hrișcă", "corn tortillas", "quinoa pasta", "clătite vegane", "lapte de soia sau de migdale", "gluten and dairy free bread". More in `lines.txt`.
- **What the model calls removed is believed,** unless a new or renamed ingredient shares a word with it. Words that say little ("ulei", "file", "pui") don't count.
- **Real lines** with what must and must not warn are in `server/internal/allergy/testdata/lines.txt`; add to it with every change of the rules.
- **Known gap:** if ingredient names use diacritics but the steps don't, "peste" in a step is read as "over", not fish.
- **The cook still reads labels.** The app says so next to the allergy list.

## Data model

Migrations live in `server/migrations/`; the tests that prove the access rules are in `server/tests/database/`.

**Shared by everyone:**

| Entity | Key fields |
|--------|------------|
| `product` | canonical name, category, default unit, barcode, nutrition, allergen tags |
| `shop` | chain, country, currency; `household_id` for one a member typed, which only they see. No branch |
| `product_alias` | shop chain + receipt text without amounts → product, pack size |
| `price_observation` | product, shop, price paid and regular price, loyalty card needed, price per kg / litre / piece, pack size, currency, the Monday of the week (no household link, and nothing that would group one receipt's rows) |

**Private to a household:**

| Entity | Key fields |
|--------|------------|
| `household`, `member`, `invite` | who belongs to which household (owner or member); 8-character invite code, valid 48 hours and for 5 people; each member's diets, allergies and `portion`; the usual meal times (`meal_times`); demo flag (demo households never feed pooled prices) |
| `pantry_item` | product, quantity and unit (or rough level: have / low / out), expires_on, whether the expiry is estimated, when the food came in, allergens its receipt named |
| `food_estimate` | food (its name without case and accents), values per 100 g, how much of it is eaten, what 1 ml, a piece, a clove, a slice and a bunch weigh, and which of these a recipe needed when the AI was asked; no values: the answer couldn't be true ([nutrition.md](nutrition.md)) |
| `category_shelf_life` | product category → typical shelf life in days, for expiry estimates; read-only for members |
| `pantry_event` | item, product, change, amount before, reason (bought, cooked, used, thrown away, corrected), batch (for Undo), list item it was ticked as, receipt line, member, time; feeds waste stats |
| `recipe` → `recipe_variant` → `recipe_version` | recipe title, cover colour, cover photo; variant name ("Original", "No eggs"), favourite flag and its own cover photo; version content (servings, ingredients, steps), step times (null in older ones), change note, and which old step each one was |
| `recipe_photo` → `recipe_photo_place` | caption; the step a photo is on, in every version that has it ([recipe-photos.md](recipe-photos.md)) |
| `meal_plan_entry` | date, meal, `dish` (0 the shared one, 1 and 2 someone's own), recipe variant, servings (null: worked out), `cooked_amount` with `cooked_unit`, `cooked_servings`, `to_cook` and `cooked_parts` (kept once cooked), `left_out` (members left out of the shared dish by name) or `for_people` (who an own dish is for), `named_at`, cooked_at, `ready_at` or `no_ready_time`, `cook_id` |
| `meal_portion` | person, date, meal, recipe variant, `part`: how much someone takes at that meal, only when they changed it. Members read all of them and write their own |
| `shopping_list_item` | name, product (once matched), category, whether it is food (when someone said), quantity, checked, checked_by, checked_at, when the tick last changed (by our clock, and by which phone's clock and session), the pantry item the tick made |
| `receipt` → `receipt_line` | shop, branch, date, time, total, currency; line: kind (item, deposit, return), raw text, name, product, quantity, unit, pack size, paid, discount with its label, loyalty card, whether it is food |
| `receipt_name` | what this household said a chain's text means; one vote for `product_alias` |
| `ai_usage` | function, provider, model, whether the answer was usable, duration, prompt and completion tokens per AI call; household when known. Members can't read the provider, model, result or duration |

**Private to a person:**

| Entity | Key fields |
|--------|------------|
| `calorie_goal` | kcal a day, share of each meal, `consent_version`, `consented_at`; no household and no history ([portions.md](portions.md#5-your-calorie-goal)) |

- **Units:** `g`, `kg`, `ml`, `l`, `pc`. Money columns sit next to a currency code.
- **Photos:** a row in `photo` per picture, the files on the server's disk ([backend.md](backend.md#photos)). Of recipes so far; receipts keep none ([0014](decisions/0014-what-receipts-share.md)).
- **Live updates:** changes to `pantry_item`, `shopping_list_item`, `meal_plan_entry`, `receipt`, `member` and `recipe` (with its variants, versions and photos), deletes included, and to a household's meal times send a `NOTIFY` with the table and the household. `meal_portion` and a member's calorie goal say `meal_plan_entry` ([backend.md](backend.md#live-updates)).

**Price comparison:** see [Prices](#prices). Money is always stored with its currency (RON first, EUR later).

### Access rules (enforced in Postgres)

| Who | Can |
|-----|-----|
| Anon | Nothing |
| Signed-in user | Read the shared catalogue; read and write their own household's rows. Each history row (`pantry_event`, `recipe_version`) can be added and deleted but not edited, except that `recipe_version.step_times` can be filled in once |
| The person | Read and write their own `calorie_goal`; nobody else can, not the owner nor the service role. The household gets parts from it, the AI a word |
| Household owner | Also rename the household, create and revoke invites |
| Backend (service role) | Everything, except adding prices directly and calorie goals |

- **Households:** created and joined only through RPCs. `create_household(name)` makes the caller the owner; `create_invite()` (owner only) returns a code; `join_household(code)` joins with it. A user belongs to one household (unique `member.user_id`). A code works for 48 hours and for 5 people; owners revoke one by deleting it. Errors: `23505` already in a household, `P0002` invalid, used-up or expired code, `42501` not allowed.
- **No cross-household links:** every household table has `household_id`, and links between them are composite foreign keys on `(id, household_id)`.
- **Pooled prices:** only `private.share_prices()` adds them, from the lines of a receipt that `save_receipt()` just saved ([0014](decisions/0014-what-receipts-share.md)). It keeps no link back, and nobody else can insert, not even the service role. Prices are read column by column: the grant leaves out system columns such as `xmin` and `ctid`, which would group one receipt's rows. `product`, `shop` and `product_alias` have the same, also without `created_at`: **a new column there needs a grant.**
- **Receipts** are written only by `save_receipt()` and `delete_receipt()`; members read theirs.
- **Trusted stamps:** for a signed-in user, triggers set `created_by`, `pantry_event.user_id`, `checked_by` and `checked_at` from the session, whatever the app sends, and later edits can't change them. The backend may set them.
- **Saving a recipe:** `create_recipe(household, title, cover, content, note, step_times)` (members only, runs with their rights) adds the recipe, an "Original" variant and version 1 together, so a failure leaves nothing half-saved.
- **Catalogue writes** (new products, aliases from corrections) go through the backend. Members never insert products. What they type goes into a **household-private product** (`product.household_id` set, readable only by that household), made by `add_pantry_items()` ([Quick-add](#quick-add-pantry-by-text-or-voice)); the shared catalogue (`household_id` null) only grows through the backend, by what receipts [bring](#receipts).

## Receipts

[#16](https://github.com/traista-eugen/merinde/issues/16), [#40](https://github.com/traista-eugen/merinde/issues/40), [#41](https://github.com/traista-eugen/merinde/issues/41). Addresses: [api.md](api.md#receipts). Code: `server/internal/api/receipts.go`, migration `20270101000000`.

1. **Read:** the photos lose their metadata, go to the AI and are forgotten. Personal data is taken out of the answer (`tasks/personal.go`). It is matched, and the total is compared with the lines.
2. **Check:** on the phone.
3. **Save:** `save_receipt()` does all of it in one transaction, one receipt per household at a time: receipt and lines, pantry, names, shared prices.

- **Money** is `numeric(12,2)` in the database and whole bani everywhere else. Only the AI's answer has fractions, which are rounded at once.
- **Once:** the phone makes the id. Another receipt with the same chain, day, time and total is refused until somebody insists.
- **Price per kg, litre or piece:** from what was paid, the quantity and the pack. Pieces of an unknown size have none, and nobody guesses. Deposits and returns never have one.
- **What everyone gets** comes only from the photo: each line of the stored answer counts for one line, and the answer for one receipt (`ai_request.receipt_id`). A name needs the chain and the text as read, a price the day and all amounts too. What a member typed, what isn't food and every shop that `private.known_chain()` doesn't list stay with the household.
- **Text is data:** the AI is told so, its answer has a fixed shape, and a new shared product's name must be short and plain. Nothing it says is saved without a person.
- **Allergies:** what the receipt names, in its text, written out by the AI or of the product the AI picked, counts for the food (`pantry_item.allergens`), whatever product is chosen, and so do the chosen product's when the food is there under another. The phone sends them back, as the answer is gone after a day. An alias that would hide an allergen is never used or shared.
- **In doubt:** quantity × unit price that isn't the line's price, two prices without a discount, lines that repeat where photos meet, or a text that others know as something else than the AI does.
- **Pantry:** dated by the purchase. Food tracked by level is refilled. Deleting with undo takes back what is left of this purchase, as unticking does.
- **Personal data** is taken out again when saving, as that text comes from a phone.

## Prices

[#15](https://github.com/traista-eugen/merinde/issues/15), [#19](https://github.com/traista-eugen/merinde/issues/19), [#20](https://github.com/traista-eugen/merinde/issues/20), [#35](https://github.com/traista-eugen/merinde/issues/35). Addresses: [api.md](api.md#spending-and-prices). Code: `server/internal/api/prices.go`, `private.prices_seen()`.

- **Whose:** everyone's shared prices. Also the household's own that weren't shared, for itself only: products and shops it named, what somebody typed or corrected, and in a demo household all.
- **Only within** the country and currency of most of the household's receipts in the last 60 days (else of the latest, else Romania, RON), and the same unit (kg, l, pc).
- **One price** per chain and week: the one in the middle. With 3 or more prices of a product, those over 5 times the middle one or under a fifth of it don't count.
- **How long:** 60 days as a price of today, 3 months in the chart. An offer counts 2 weeks from its Monday, then the price before the discount.
- **A list item** stands for its product, else products of the same name, else those that only add a number: "lapte" for "Lapte 3,5%", never "Lapte de cocos". Of several, the cheapest at each chain.
- **Pieces of what is sold by weight** ("4 bananas") are weighed by the household's [estimates](nutrition.md); without one, the item has no price.
- **One amount** per item at every shop: what the list says, else the pack that most of the prices are for. Whole packs aren't counted: 200 g of a 400 g pot cost half of it.
- **A price that a shop doesn't have** counts at the middle one of the others, the average of two when they are even.
- **Split:** the pair that saves most against the cheapest shop, for what that one has a price for. The two together must have all of it. The rest is left out of the sums and named. Thresholds: [Compare shops](design/pantry-plan-list.md#compare-shops-sheet-medium).

## Food waste

[#34](https://github.com/traista-eugen/merinde/issues/34). Address: [api.md](api.md#spending-and-prices). Code: `server/internal/api/waste.go`.

- **What counts:** each `pantry_event` with the reason `thrown_away`. Food that expired counts once somebody says on Use soon that it was thrown away: many eat it after its date, and most dates are estimates. Undone isn't waste.
- **When:** by the day on the phone (`zone`), not UTC.
- **Its value:** what this very food had cost, by the receipt that brought it, for the part thrown away. Without a receipt it is an estimate: what the same food cost in the week nearest to that day, in the middle of what was paid ([whose prices, and what a name stands for](#prices)).
- **No amount:** food tracked roughly counts as one pack, half of one when it was low. Without a price it counts as an item only.
- **One currency:** the one the household shops in. Nothing paid in another is added.

## Ingredient matching

The same food shows up as "2 cloves garlic" (recipe), "GARL 250G" (receipt) and "garlic" (pantry).

1. Every recipe ingredient, pantry item, list item and receipt line points to a `product`.
2. A receipt line's text is looked up for that chain, first in what the household said (`receipt_name`), then in what most households say (`product_alias`). That beats what the AI made of it, but when it picked another product than the others say, somebody has to look.
3. The AI reads the whole receipt in one request, as it is a photo. It gets up to 300 products, the household's latest first, and must pick one or propose a new one.
4. Units convert through a small table (g/kg, ml/l, pieces), plus per-product rules where needed (1 clove of garlic ≈ 5 g).
   - In the app: `KitchenMeasure` (spoons and cups, and grams per piece, clove, slice or ml of common foods, by their English and Romanian names). Prepared foods (tomato paste, garlic powder) get no rule, and the weight of a piece only counts when the name is the food itself ("red onion", not "cherry tomatoes" or "red cabbage").
   - Units nobody can compare ("1 can" against 400 g) count as have, with "You have 400 g", and cooking subtracts nothing.
5. When a user corrects a wrong match, that is their household's answer from then on, and one vote for everyone's.

**Have / not enough / missing** ([#7](https://github.com/traista-eugen/merinde/issues/7)) is worked out on the phone, from the pantry it already has (`RecipeStock`):

- Same product, or same name without case, diacritics and plurals (`FoodName`, with a list of foods that differ only in their ending: "pesto" and "pește", "măr" and "mare"). A looser match ("oil" and "Sunflower oil") only counts for oil, salt, flour, sugar and vinegar that are tracked roughly, and not for another food ("Vanilla sugar").
- Several rows of one food add up, soonest to expire first. Expired food comes last, and the recipe says when it counts on it. Two ingredients that need the same food share it.
- Within 2% is enough.

## External services

- AI providers: addresses in `server/internal/ai/providers.go`
- Open Food Facts: barcode lookup and nutrition
