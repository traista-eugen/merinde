# API

What the apps call for a household's data ([#94](https://github.com/traista-eugen/merinde/issues/94)). Accounts, error format and general codes: [backend.md](backend.md). The rules behind it: [architecture.md](architecture.md). Code: `server/internal/api/`.

## For all of them

- Every address needs `Authorization: Bearer <token>`. No request names the household: it is the caller's.
- JSON with `snake_case` keys. An answer has every key; what isn't there is `null`. Ignore keys and values you don't know.
- **Null and missing differ.** In a `PATCH` only sent keys change.
- **Ids** are UUIDs, in either case; answers use lower case. Compare them as UUIDs.
- **Dates** are `YYYY-MM-DD` by the phone's calendar. **Times** in answers are always UTC with milliseconds (`2026-12-28T10:00:00.000Z`); requests take any offset.
- `204` has no body. Deleting what is gone already is `204` too.
- Anything can also answer `invalid_request` (400), `not_signed_in` (401), `internal` (500) or `unavailable` (503); all but creating and joining a household also `no_household` (403). "Codes" names the others.

| Code | Status | Means |
|------|--------|-------|
| `no_household` | 403 | The caller isn't in one: show "Create or join" |
| `gone` | 404 | It, or something the request names, isn't there (any more), or belongs to others |
| `changed` | 409 | It changed meanwhile, maybe by your own request whose answer got lost: read again |
| `already_in_household` | 409 | |
| `owner_only` | 409 | |
| `last_variant` | 409 | A recipe keeps one variant: delete the recipe |
| `invalid_invite` | 404 | Wrong, used up or expired |
| `too_large` | 413 | More than 256 KB in one request, or more ticks than allowed. Send less at once |
| `ai_busy` | 429 | The household has 2 AI requests running: try again after `Retry-After` |
| `invalid_output` | 502 | The AI's answer couldn't be used |
| `ai_unavailable` | 503 | No AI provider answers |
| `timeout` | 504 | The AI took too long |

**Send again or give up?** 5xx and no answer: send the same request again later. 401: sign in, keep what is unsent. 413: split it. 429: wait. Only 400, 403, 404 and 409 are final. An [AI request](#ai) keeps its `id` when it is sent again.

**Every request is safe to repeat:** nothing is added, counted or taken twice, except that a new invite is only recognised for a minute. But after a lost answer, some second answers don't say that the first try worked:

| Request | The second answer | So |
|---------|-------------------|----|
| `POST /v1/household`, `join` | `already_in_household` | Read the household |
| `POST /v1/household/invites` | The same invite, for a minute and while nobody has used it; later a new one | |
| `POST /v1/variants/{id}/versions` | `changed` | Read the versions |
| `POST /v1/plan` | `planned: true` where the same recipe, servings and eaters are there by now, also if someone else planned them | |
| `POST /v1/list` | No `additions` for what the first try added or raised | Read the list; there is no Undo |

| Limit | |
|-------|-|
| A request | 256 KB |
| Names of a household, member, variant, pantry or list item | 1 to 80 characters |
| `diets`, `allergies` | 50 each, of 1 to 200 characters |
| `ids` (`plan/remove`, `list/clear`) | 1,000 |
| `items` (list), `additions`, `changes` (pantry) | 1 to 60 |
| `meals` | 1 to 28 |
| `ticks` | 200 |
| Texts for the AI | 500 characters; a list 5,000 |

Characters are Unicode code points (`unicodeScalars` in Swift).

## Household

`Household` = `id`, `name`, `members`: [`Member`]. `Member` = `user_id`, `display_name`, `role` (`owner`, `member`), `diets`, `allergies`, `allergy_checks`. `Invite` = `id`, `code`, `expires_at`, `uses`, `max_uses`.

| Address | Sends | Gets | Codes |
|---------|-------|------|-------|
| `GET /v1/household` | | `Household` | |
| `POST /v1/household` | `name` | `Household` | `already_in_household` |
| `POST /v1/household/join` | `code` (any case, spaces and dashes are fine) | `Household` | `invalid_invite`, `already_in_household` |
| `PATCH /v1/household` | `name` | `Household` | `owner_only` |
| `PATCH /v1/household/me` | any of `display_name`, `diets`, `allergies` | the stored `Member` | |
| `GET /v1/household/invites` | | `invites`: those that still work, newest first | |
| `POST /v1/household/invites` | | `Invite` | `owner_only` |
| `DELETE /v1/household/invites/{id}` | | 204 | `owner_only` |

- `POST /v1/household` and `join` work without a household.
- Diets and allergies are stored exactly as sent, or refused. Compare the answer all the same.

## Pantry

`PantryItem` = `id`, `product_id`, `name`, `category`, `quantity` + `unit` (`g`, `kg`, `ml`, `l`, `pc`) or `level` (`have`, `low`, `out`), `expires_on`, `expiry_estimated`.

| Address | Sends | Gets | Codes |
|---------|-------|------|-------|
| `GET /v1/pantry` | | `items`, soonest to expire first | |
| `PATCH /v1/pantry/{id}` | any of `quantity`, `unit`, `level`, `expires_on` (null: back to the estimate) | `PantryItem` | `gone` |
| `DELETE /v1/pantry/{id}` | | 204 | |
| `GET /v1/pantry/{id}/events?limit=10` | | `events`, newest first | `gone` |
| `PUT /v1/pantry/batches/{id}` | `changes`: 1 to 60, all or none | `items`: one per food that changed | `gone` |
| `DELETE /v1/pantry/batches/{id}` | | `undone`: how many | |

- **Food that ran out** is listed once per product, and not at all when there is more of it.
- **A change** is `{action: "add", name or product_id, quantity?, unit?, level?, expires_on?, expiry_estimated?}`, `{action: "used" | "thrown_away" | "cooked", item_id, quantity?, unit?}` or `{action: "set", item_id, quantity and unit, or level}`. See [Pantry corrections](architecture.md#pantry-corrections).
- **The phone makes the batch id.** The same id again changes nothing and gives the items as they are now. `DELETE` is Undo, and safe to repeat.
- **An event** = `id`, `reason` (`bought`, `cooked`, `used`, `thrown_away`, `corrected`), `change`, `unit`, `level`, `quantity_before`, `unit_before`, `level_before`, `user_id`, `occurred_at`, `from_list` (bought by ticking).

## Recipes

`Recipe` = `id`, `title`, `cover_colour`, `variants`: [`id`, `name`, `is_favourite`, `current`: `Version`]. `Version` = `id`, `number`, `content`, `change_note`, `created_by`, `created_at`, `check`: `Check`.

| Address | Sends | Gets | Codes |
|---------|-------|------|-------|
| `GET /v1/recipes` | | `recipes`, oldest first, variants too | |
| `DELETE /v1/recipes/{id}` | | 204 | |
| `PATCH /v1/variants/{id}` | any of `name` (1 to 80), `is_favourite` | `id`, `name`, `is_favourite` | `gone` |
| `DELETE /v1/variants/{id}` | | 204 | `last_variant` |
| `GET /v1/variants/{id}/versions` | | `versions`, newest first | `gone` |
| `POST /v1/variants/{id}/versions` | `restore`: a version's id; `current`: the id of the newest one the phone shows | the new `Version` | `gone`, `changed` |

- **`content`** goes out as it is stored, with fields the app may not know. The database copies it for a restore, so nothing gets lost.
- **A restore** is a new version with the note `Restored version N`, which the app translates. The server picks the number. If there is a newer version than `current`, nothing is saved: `changed`.
- New recipes, variants and edits: [AI](#ai).

### Allergies

The rules are only on the server ([architecture.md](architecture.md#allergy-check)). Every `Version` has the result for everyone in the household, made anew for each answer; read the recipes again after someone changes an allergy.

`Check` = `conflicts`, `unchecked`. **Without a warning only when both are empty.**

| Part | Has |
|------|-----|
| `conflicts` | `person_id`, `person` (their name, or `Member 2`), `allergy` (as they wrote it), `allergen` (one of the [14](architecture.md#allergy-check), null for a word of their own), `ingredient`, `found_by`: `tag`, `keyword` (a word in the name), `step` (then `ingredient` is the step's text) |
| `unchecked` | `person_id`, `person`, `allergy`: no list of words covers it ("kiwi"), so the cook must look |
| `people` | `id`, `name`: who it was checked for. Only in an answer to an AI request |

`allergy_checks` of a `Member` says how each stored allergy is understood: `allergy`, `codes` (the allergens it names), `unchecked` (the parts that no list covers, empty when all of it is). For "kiwi și nuci": `["nuts"]`, `["kiwi"]`.

## Meal plan

`Meal` = `id`, `planned_on`, `meal` (`breakfast`, `lunch`, `dinner`, `snack`), `variant_id` (null: the recipe was deleted), `servings`, `eaters` (null: everyone), `cooked_at`.

| Address | Sends | Gets | Codes |
|---------|-------|------|-------|
| `GET /v1/plan?from=2026-10-30` | | `meals` from that day on | |
| `POST /v1/plan` | `meals`: 1 to 28 of `planned_on`, `meal`, `variant_id`, `replaces`, `servings?`, `eaters?` | `meals`: for each `planned_on`, `meal`, `planned`, `kept`, `id`, `variant_id` | `gone` |
| `PATCH /v1/plan/{id}` | `cooked`: true or false | `Meal` | `gone` |
| `POST /v1/plan/remove` | `ids` | 204 | |

- **`replaces` is required:** the id of the meal the phone shows there, or null for an empty place. If something else is there by now, that stays: `planned: false`, `kept: "changed"`. A cooked meal always stays: `kept: "cooked"`.
- Marking twice keeps the first `cooked_at`.

## Shopping list

`ListItem` = `id`, `product_id`, `name`, `quantity` (null: some), `unit`, `category`, `is_food` (null: nobody said), `checked`, `checked_by`, `checked_at`, `created_by`.

| Address | Sends | Gets | Codes |
|---------|-------|------|-------|
| `GET /v1/list` | | `items`, oldest first | |
| `POST /v1/list` | `items`: 1 to 60 of `name`, `product_id?`, `quantity?`, `unit?`, `is_food?` | `additions`: `id`, `added`, `quantity`, `previous_quantity` | `gone` (the product) |
| `POST /v1/list/undo` | `additions`, as they came | 204 | |
| `PATCH /v1/list/{id}` | `quantity` (null: some), `unit?` | `ListItem` | `gone` |
| `PUT /v1/list/{id}` | `name`, `product_id?`, `quantity?`, `unit?`, `is_food?` | `ListItem`, under its old id and not ticked | `gone` |
| `DELETE /v1/list/{id}` | | 204 | |
| `POST /v1/list/clear` | `ids` | 204; what isn't ticked any more stays | |
| `POST /v1/list/ticks` | `sent_at`, `ticks`: up to 200 of `item_id`, `checked`, `at` | `ticks`: `item_id`, `result`, in the same order | `too_large` |

- **Adding** a food that is there already raises its amount, never adds up. Rows that didn't change aren't in `additions`.
- **Undo** leaves alone what was ticked or got another amount since.
- **`is_food: false`** (from [`/v1/ai/list`](#ai)) gives the category `non_food`: ticked, it doesn't go into the pantry.

| Tick's `result` | Means |
|-----------------|-------|
| `saved` | Also when it was saved before |
| `outdated` | A later tap won, someone else's or from this phone |
| `gone` | The item isn't on the list any more |
| `refused` | It can't be used: no id, time or `checked` |

The phone can forget a tick with any of these results. Read the list for how things are. One bad tick doesn't hold up the others.

## AI

An answer can take up to 2 minutes; let the phone wait 165 seconds. No answer says which provider or model it came from.

| Address | Sends, besides `id`, `today`, `locale?` | Gets | Codes |
|---------|-------|------|-------|
| `POST /v1/ai/recipes` | `request`, `servings?` (4), `eaters?`, `use_pantry?` | `saved`, `recipe`: `Recipe`, `draft`: `title`, `cover_colour`, `content`; `check` | |
| `POST /v1/ai/edits` | `variant_id`, `version`, `change`, `eaters?`, `use_pantry?` | `saved`, `version`: `Version`, `changes`: places of new or different `ingredients` and `steps`; `check` | `gone`, `changed` |
| `POST /v1/ai/variants` | `variant_id`, `version`, `request`, `eaters?`, `use_pantry?` | `saved`, `variant` with its `current`; `check` | `gone`, `changed` |
| `POST /v1/ai/plan` | `meals`: 1 to 28 of `planned_on`, `meal`, `replaces`, on at most 7 days; `request?`, `prefer_favourites?`, `eaters?`, `use_pantry?` | `meals`, `people`, `unchecked` | |
| `POST /v1/ai/list` | `text` (up to 5,000 characters), `shopping?` | `items` | |

All of them also `ai_busy`, `invalid_output`, `ai_unavailable`, `timeout`.

- **`id`** is a UUID the phone makes for each tap, and keeps until it has an answer. Sent again with the same body it is paid for once: the server waits for the first one, or gives its answer again for a day. After an error it is a new try. With another body it is `invalid_request`.
- **Hanging up** doesn't stop it: what it made is saved, and is in the lists. Ask again with the same `id` for the answer.
- **`today`** is the phone's date. **`eaters`** are member ids, null for everyone; their allergies decide. **`use_pantry`** is true unless sent. Texts have up to 500 characters.
- **`saved: false`**: it goes against an eater's allergy, so nothing was saved, and what would have been is null. `check` says why. A new recipe's text is in `draft`.
- **`version`** is the number on the phone's screen. When there is a newer one: `changed`, and nothing is paid.
- **`change_note`** of a new recipe is `Written from "…"`, which the app translates.

**`meals` of a plan**, in the order they were asked for: `planned_on`, `meal`, `planned`, `kept`, `id`, `variant_id`, `title`, `conflicts`.

| `kept` | Means |
|--------|-------|
| null | It is `planned`, with `id` and `variant_id` |
| `changed` | Someone changed the meal, or deleted the recipe meanwhile |
| `cooked` | It is cooked already |
| `allergy` | What the AI wanted goes against someone's; `title` and `conflicts` say what |

**`items` of a list** aren't saved: show them first. `name`, `is_food`, `action` (`add`, `used`, `thrown_away`, `set`), `quantity` + `unit` or `level`, `expires_on`, `expiry_estimated`, and `product`: `id`, `name`, `default_unit`, `score` (0.5 to 1), or null when the catalogue has nothing close. With `shopping` every action is `add`, and household goods come too, with `is_food: false`. Send `is_food` on to `POST /v1/list`.

## Live updates

`GET /v1/live` stays open and sends [server-sent events](https://html.spec.whatwg.org/multipage/server-sent-events.html):

```
event: connected
data: {}

event: changed
data: {"table":"shopping_list_item"}

: ping
```

| Event | The phone |
|-------|-----------|
| `connected` | Reads everything it shows. Comes first, and again whenever the server may have missed something |
| `changed` | Reads what `table` names, see below. Deletes count, own changes too. One change is one event per table |
| `: ping` | Nothing. Every 25 s; none for a minute means the connection is dead |

| `table` | Read again |
|---------|------------|
| `shopping_list_item`, `pantry_item`, `meal_plan_entry` | The list, the pantry, the plan |
| `recipe` | The recipes: one of them, a variant or a version was added, changed or deleted |
| `member` | The household: someone joined, left, or changed their name, diets or allergies |

- Ignore a `table` you don't know. A new name for the household sends nothing.
- **When it ends, connect again** after a second, then less often. The answer to that says why: `not_signed_in`, `no_household`, or `unavailable` while the server can't hear of changes.
- 10 streams per user; one more ends the oldest.
