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
| `changed` | 409 | Someone else changed it meanwhile: read again |
| `already_in_household` | 409 | |
| `owner_only` | 409 | |
| `last_variant` | 409 | A recipe keeps one variant: delete the recipe |
| `invalid_invite` | 404 | Wrong, used up or expired |
| `too_large` | 413 | Send less at once |

**Send again or give up?** 5xx and no answer: send the same request again later. 401: sign in, keep what is unsent. 413: split it. Only 400, 403, 404 and 409 are final.

## Household

`Household` = `id`, `name`, `members`: [`Member`]. `Member` = `user_id`, `display_name`, `role` (`owner`, `member`), `diets`, `allergies`. `Invite` = `id`, `code`, `expires_at`, `uses`, `max_uses`.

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

`Recipe` = `id`, `title`, `cover_colour`, `variants`: [`id`, `name`, `is_favourite`, `current`: `Version`]. `Version` = `id`, `number`, `content`, `change_note`, `created_by`, `created_at`.

| Address | Sends | Gets | Codes |
|---------|-------|------|-------|
| `GET /v1/recipes` | | `recipes`, oldest first, variants too | |
| `DELETE /v1/recipes/{id}` | | 204 | |
| `PATCH /v1/variants/{id}` | any of `name` (1 to 80), `is_favourite` | `id`, `name`, `is_favourite` | `gone` |
| `DELETE /v1/variants/{id}` | | 204 | `last_variant` |
| `GET /v1/variants/{id}/versions` | | `versions`, newest first | `gone` |
| `POST /v1/variants/{id}/versions` | `restore`: a version's id | the new `Version` | `gone` |

- **`content`** goes out as it is stored, with fields the app may not know. The database copies it for a restore, so nothing gets lost.
- **A restore** is a new version with the note `Restored version N`, which the app translates. The server picks the number.
- New recipes, variants and edits come with the AI functions ([#95](https://github.com/traista-eugen/merinde/issues/95)).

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
- **`is_food: false`** (from `pantry-parse`) gives the category `non_food`: ticked, it doesn't go into the pantry.

| Tick's `result` | Means |
|-----------------|-------|
| `saved` | Also when it was saved before |
| `outdated` | A later tap, maybe someone else's, won |
| `gone` | The item isn't on the list any more |
| `refused` | It can't be used: no id, time or `checked` |

The phone can forget a tick with any of these results. Read the list for how things are. One bad tick doesn't hold up the others.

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
| `connected` | Reads all three lists. Comes first, and again whenever the server may have missed something |
| `changed` | Reads that one: `pantry_item`, `shopping_list_item` or `meal_plan_entry`. Deletes count, own changes too |
| `: ping` | Nothing. Every 25 s; none for a minute means the connection is dead |

- **When it ends, connect again** after a second, then less often. The answer to that says why: `not_signed_in`, `no_household`, or `unavailable` while the server can't hear of changes.
- 10 streams per user; one more ends the oldest.
