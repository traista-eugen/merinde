# API

What the apps call for a household's data ([#94](https://github.com/traista-eugen/merinde/issues/94)). Accounts, error format and general codes: [backend.md](backend.md). The rules behind it: [architecture.md](architecture.md). Code: `server/internal/api/`.

## For all of them

- Every address needs `Authorization: Bearer <token>`. No request names the household: it is the caller's.
- JSON with `snake_case` keys. An answer has every key; what isn't there is `null`. Ignore keys and values you don't know.
- **Null and missing differ.** In a `PATCH` only sent keys change.
- **Ids** are UUIDs, in either case; answers use lower case. Compare them as UUIDs.
- **Dates** are `YYYY-MM-DD` by the phone's calendar. **Times** in answers are always UTC with milliseconds (`2026-12-28T10:00:00.000Z`); requests take any offset.
- `204` has no body. Deleting what is gone already is `204` too.
- Anything can also answer `invalid_request` (400), `not_signed_in` (401), `internal` (500) or `unavailable` (503); all but your calorie goal, and creating and joining a household, also `no_household` (403). "Codes" names the others.

| Code | Status | Means |
|------|--------|-------|
| `no_household` | 403 | The caller isn't in one: show "Create or join" |
| `gone` | 404 | It, or something the request names, isn't there (any more), or belongs to others |
| `changed` | 409 | It changed meanwhile, maybe by your own request whose answer got lost: read again |
| `update_app` | 409 | This version of the app can't show it safely |
| `already_in_household` | 409 | |
| `owner_only` | 409 | |
| `last_variant` | 409 | A recipe keeps one variant: delete the recipe |
| `goal_too_low` | 400 | A [calorie goal](#your-calorie-goal) under 1,200 kcal: "follow a doctor's plan" |
| `invalid_invite` | 404 | Wrong, used up or expired |
| `too_large` | 413 | More than 256 KB in one request, or more ticks than allowed: send less at once. A [photo](#photos) over 4 MB or 2048 px, or the [photos of a receipt](#receipts) over 6 MB together or 2048 px: make them smaller |
| `no_space` | 507 | The server's disk is nearly full, so it takes no new [photos](#photos). Keep the photo and try again after hours, not seconds; everything else works |
| `unknown_product` | 404 | A line of a [receipt](#receipts) names a product that isn't there any more. `error.id` is that product: choose another. **Keep the receipt** |
| `receipt_exists` | 409 | It looks like a [receipt](#receipts) that is saved already. `error.id` is that one |
| `text_too_long` | 400 | A text for the AI is over its limit |
| `ai_refused` | 400 | The AI won't answer this text: write it differently |
| `stopped` | 409 | The phone stopped this AI request |
| `ai_busy` | 429 | The household has 2 AI requests running: try again after `Retry-After` |
| `invalid_output` | 502 | The AI's answer couldn't be used |
| `ai_unavailable` | 503 | No AI provider answers |
| `timeout` | 504 | The AI took too long |

**Send again or give up?** 5xx and no answer: send the same request again later (`no_space`: much later). 401: sign in, keep what is unsent. 413: split it, or make the photo smaller. 429: wait. Only 400, 403, 404 and 409 are final. An [AI request](#ai) keeps its `request_id` when it is sent again.

**Every request is safe to repeat:** nothing is added, counted or taken twice, except that a new invite is only recognised for a minute. But after a lost answer, some second answers don't say that the first try worked:

| Request | The second answer | So |
|---------|-------------------|----|
| `POST /v1/household`, `join` | `already_in_household` | Read the household |
| `POST /v1/household/invites` | The same invite, for a minute and while nobody has used it; later a new one | |
| `POST /v1/variants/{id}/versions` | `changed` | Read the versions |
| `POST /v1/plan` | `planned: true` where the same dishes are there by now (recipe, servings, people), also if someone else planned them, and also where an own dish took the place of a shared one nobody would eat. A time or a cook sent along is saved | `changed` can still mean it worked, when the request had an `id` of a dish that got a new one, or someone joined since: read the plan |
| `POST /v1/list` | No `additions` for what the first try added or raised | Read the list; there is no Undo |

| Limit | |
|-------|-|
| A request | 256 KB; a [photo](#photos) 4 MB; the [photos of a receipt](#receipts) 6 MB |
| Names of a household, member, variant, pantry or list item | 1 to 80 characters |
| `diets`, `allergies` | 50 each, of 1 to 200 characters |
| `ids` (`plan/remove`, `list/clear`) | 1,000 |
| `items` (list), `additions`, `changes` (pantry) | 1 to 60 |
| `meals` | 1 to 28 |
| `own_dishes` of a meal | 2 |
| `ticks` | 200 |
| `lines` of a receipt | 200 |
| Texts for the AI | 500 characters; a list 4,000. Over it: `text_too_long` |

Characters are Unicode code points (`unicodeScalars` in Swift), counted without spaces at the ends.

## Household

`Household` = `id`, `name`, `meal_times` (when each meal is usually ready, such as `{"dinner": "19:00"}`; a meal without a time isn't in it), `members`: [`Member`]. `Member` = `user_id`, `display_name`, `role` (`owner`, `member`), `diets`, `allergies`, `allergy_checks`, `portion` (servings they eat of a dish, 0.5 to 2 in steps of 0.25; null: not set, counts as 1). `Invite` = `id`, `code`, `expires_at`, `uses`, `max_uses`.

| Address | Sends | Gets | Codes |
|---------|-------|------|-------|
| `GET /v1/household` | | `Household` | |
| `POST /v1/household` | `name` | `Household` | `already_in_household` |
| `POST /v1/household/join` | `code` (any case, spaces and dashes are fine) | `Household` | `invalid_invite`, `already_in_household` |
| `PATCH /v1/household` | `name` (only the owner) or `meal_times` (anyone), or both | `Household` | `owner_only` |
| `PATCH /v1/household/me` | any of `display_name`, `diets`, `allergies` | the stored `Member` | |
| `PATCH /v1/household/members/{id}` | `portion` (or null), of anyone in the household | the stored `Member` | `gone` (not a member) |
| `GET /v1/household/invites` | | `invites`: those that still work, newest first | |
| `POST /v1/household/invites` | | `Invite` | `owner_only` |
| `DELETE /v1/household/invites/{id}` | | 204 | `owner_only` |

- `POST /v1/household` and `join` work without a household.
- `meal_times` changes only the meals it names, `breakfast`, `lunch`, `dinner` or `snack`; null takes a time away.
- Only the portion of someone else can be changed, not their name, diets or allergies.
- Diets and allergies are stored exactly as sent, or refused. Compare the answer all the same.

## Your calorie goal

Only the caller's own, and needs no household. The rules: [portions.md](portions.md#5-your-calorie-goal).

`Goal` = `kcal` (a day), `shares` (`breakfast`, `lunch`, `dinner`, `snack`: whole percent of the day, together 100), `consent_version`, `consented_at`.

| Address | Sends | Gets | Codes |
|---------|-------|------|-------|
| `GET /v1/me/calorie-goal` | | `goal`: `Goal`, or null | |
| `PUT /v1/me/calorie-goal` | `kcal` (1,200 to 4,500), `consent_version` (1 to 40 characters), `shares?` (all four; left out: 25, 35, 30, 10) | `goal`: the stored `Goal` | `goal_too_low` |
| `DELETE /v1/me/calorie-goal` | | 204 | |

- **`consent_version`** is which text they agreed to, sent every time. `consented_at` stays the same until the version changes.
- **Nobody else gets any of this.** The household sees only [`parts`](#meal-plan), and its phones are told to read the plan again, not why.

## Pantry

`PantryItem` = `id`, `product_id`, `name`, `category`, `quantity` + `unit` (`g`, `kg`, `ml`, `l`, `pc`) or `level` (`have`, `low`, `out`), `expires_on`, `expiry_estimated`, `allergens`: codes, the product's and those a receipt named.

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

`Recipe` = `id`, `title`, `cover_colour`, `cover_photo_id`, `variants`: [`id`, `name`, `is_favourite`, `cover_photo_id`, `current`: `Version`]. `Version` = `id`, `number`, `content`, `change_note`, `created_by`, `created_at`, `checks`: [`Check`] ([Allergies](#allergies)), `times`: `Times` or null, `nutrition`: `Nutrition` or null, `photos`: [`StepPhoto`] ([Photos on recipes](#photos-on-recipes)).

| Address | Sends | Gets | Codes |
|---------|-------|------|-------|
| `GET /v1/recipes` | | `recipes`, oldest first, variants too | |
| `PATCH /v1/recipes/{id}` | `cover_photo_id`, `replaces` | `id`, `cover_photo_id` | `gone`, `changed` |
| `DELETE /v1/recipes/{id}` | | 204 | |
| `PATCH /v1/variants/{id}` | any of `name` (1 to 80), `is_favourite`, `cover_photo_id` with `replaces` | `id`, `name`, `is_favourite`, `cover_photo_id` | `gone`, `changed` |
| `DELETE /v1/variants/{id}` | | 204 | `last_variant` |
| `GET /v1/variants/{id}/versions` | | `versions`, newest first | `gone` |
| `POST /v1/variants/{id}/versions` | `restore`: a version's id; `current`: the id of the newest one the phone shows | the new `Version` | `gone`, `changed` |

- **`content`** goes out as it is stored, with fields the app may not know, such as `unsure_allergens`. The database copies it for a restore, so nothing gets lost.
- **`Times`** = `total_minutes`, `hands_on_minutes`, `steps`: one per step of `content`, in its order: `name`, `minutes`, `hands_off`, `during`, `uses`, `cook_through` ([what they mean](cooking-times.md#1-step-times)).
  - **Numbers count from 1,** unlike the places in `checks` and `changes`: `during` is a step, or null; `uses` are ingredients of `content`.
  - **Show its totals,** worked out from the steps. `content.total_minutes` is for older apps, and for a version with `times: null`, saved before there were any: [add them](#ai).
  - They are for the servings of `content`, and don't change with them.
- **`Nutrition`** of one serving: [below](#nutrition). Null for a recipe without ingredients.
- **A restore** is a new version with the note `Restored version N`, which the app translates. The server picks the number. If there is a newer version than `current`, nothing is saved: `changed`.
- New recipes, variants and edits: [AI](#ai).

### Allergies

The rules are only on the server ([architecture.md](architecture.md#allergy-check)). Every `Version` has `checks`: one `Check` per member of the household who has allergies, against today's allergies, never stored. Read the recipes again after someone changes an allergy.

| `Check` | |
|----------|-|
| `user_id` | The member |
| `conflicts` | `allergy` (as they wrote it), `allergen` (one of the [14](architecture.md#allergy-check), null for a word of their own), `ingredient` or `step` (its place in `content`, from 0; the other is null), `text` (the ingredient's name, or the step) |
| `unchecked` | Allergies the cook must check: texts such as "kiwi" that no list of words covers, and those an edit left [unsure](architecture.md#allergy-check) (`unsure_allergens` in `content`) |

**Without a warning only when both lists of everyone who eats are empty.** A step is only named for an allergen that no ingredient has.

`allergy_checks` of a `Member` says how each stored allergy is understood: `allergy`, `codes` (the allergens it names), `unchecked` (the parts that no list covers, empty when all of it is). For "kiwi și nuci": `["nuts"]`, `["kiwi"]`.

### Nutrition

What the numbers mean and where they come from: [nutrition.md](nutrition.md). Worked out for every answer from what the household knows now, never stored.

| `Nutrition` | |
|-------------|-|
| `per_serving` | `kcal`, `protein`, `carbs`, `fat`, `saturated_fat` (a part of `fat`), in grams, of one serving of `content.servings`. Null while an ingredient is `not_estimated`, or when nothing with calories could be counted |
| `estimated` | Show `~`: something in it is an estimate, or it is `incomplete` |
| `incomplete` | An ingredient isn't counted, so there is more in it than the numbers say. Not for a little pepper "to taste". Never show them without [saying so](nutrition.md#a-number-that-isnt-complete) |
| `can_ask` | [Asking the AI](#ai) can still tell something: a food without an estimate, or a weight nobody has asked about. Offer it, on a tap |
| `ingredients` | One per ingredient of `content`, in its order: `source` (`open_food_facts`, `label`, `estimate`; null when it isn't counted), `estimated`, `kcal` it adds to a serving (null when it isn't counted), `left_in_pan` (oil for frying, of which only a part counts), `missing` |
| `missing` | Null, or why it isn't counted: `no_amount`, `no_weight`, `no_value`, `not_estimated` ([what they mean](nutrition.md#what-doesnt-count)). Treat one you don't know as `no_value` |

- **Round for the screen:** calories to 10, grams to 1.
- Never ask because a screen opens.
- **A day** has no address of its own: add up one serving of each dish that the same people eat ([rules](nutrition.md#per-day)).
- **`product.nutrition`**, for whoever writes it ([#17](https://github.com/traista-eugen/merinde/issues/17)): `source` (`open_food_facts` or `label`), `per` (`100g` or `100ml`), `kcal`, `protein`, `carbs`, `fat`, `saturated_fat`, `fibre`, `alcohol`; null or missing is what the package doesn't say. Values that can't be true are ignored when read.

## Meal plan

`Meal` = one dish of a meal: `id`, `planned_on`, `meal` (`breakfast`, `lunch`, `dinner`, `snack`), `dish` (0: the shared one, 1 and 2: [someone's own](portions.md#6-separate-food-for-some-of-you)), `variant_id` (null: the recipe was deleted), `servings`, `left_out`, `for_people` (null: the shared one), `eaters` (null: everyone), `cooked_at`, `ready_at`, `no_ready_time`, `cook_id`, `cooked_amount` + `cooked_unit` (`g` or `ml`: what the whole cooked dish came to, null when nobody said), `cooked_servings` (how many were really cooked, null: as many as `to_cook`), `parts`: [`user_id`, `part`], `to_cook`. Most meals have only the shared dish.

- **`left_out`** are the ids of the members left out of the meal by name; on an own dish it is empty. **`for_people`** are those an own dish is for. **`eaters`** are who eats this dish at this moment: of the shared one everyone else, so also who joined after the meal was planned; of a cooked one, those who were members then. It can be empty for a cooked dish whose people have left.
- **`ready_at`** is a time at home, `"19:00"`; null means the household's usual time for that meal, unless **`no_ready_time`** is true. **`cook_id`** is whose phone says when to start; null: everyone's.
- **`parts`** are who takes how many servings of the dish, 0.5 to 2 in steps of 0.25: one for each eater who is in the household now, in the order they joined. It doesn't say where a part comes from ([what counts](portions.md#rules-1)).
- **`servings`** is a number only when someone chose it; null: worked out. **`to_cook`** is what to cook either way, 1 to 20 when worked out: `servings`, else the parts together, rounded up. Scale the recipe and the missing list by `to_cook`.
- **Once cooked,** `parts` and `to_cook` stay as they were at that moment, whatever changes later, until `cooked: false`. Only `PUT /v1/plan/{id}/part` still changes one, and turning off a goal takes what came from it out of the parts, not out of `to_cook`: that much was cooked. Undo of a removed dish marks it cooked again, with the parts of that moment.

| Address | Sends | Gets | Codes |
|---------|-------|------|-------|
| `GET /v1/plan?from=2026-10-30&dishes=all` | | `meals` from that day on, a row for each dish, the shared one first | `update_app` |
| `POST /v1/plan` | `meals`: 1 to 28 of `planned_on`, `meal`, `variant_id` or `id`, `replaces`, `servings?`, `left_out?`, `ready_at?`, `no_ready_time?`, `cook_id?`, `own_dishes?`: up to 2 of `variant_id` or `id`, `for_people`, `servings?`, `cook_id?` | `meals`: for each dish that is there now `planned_on`, `meal`, `dish`, `planned`, `kept`, `id`, `variant_id`; one row, without ids, for a meal that isn't planned | `gone` |
| `PATCH /v1/plan/{id}?dishes=all` | any of `cooked` (true or false), `ready_at`, `no_ready_time`, `cook_id`, `cooked_amount` with `cooked_unit`, `cooked_servings` | `Meal` | `gone`, `update_app` |
| `PUT /v1/plan/{id}/part` | `part`: 0.5 to 2 in steps of 0.25, or null for what is worked out | `Meal` | `gone`, `changed` (the caller doesn't eat this dish) |
| `POST /v1/plan/remove?dishes=all` | `ids` | 204 | `update_app` |

- **`dishes=all`** says that the app shows every dish of a meal, however many. Without it, the answer is `update_app` as long as someone has an own dish from that day on: an older app would show one dish as everyone's, and hide the others with their allergy warnings. It says that it couldn't load the plan. An app that has the plan open from before can't remove or change a dish of such a meal by its `id` either; it keeps showing that old plan until it is restarted.
- **`replaces` is required:** the ids of all dishes the phone shows there, or null for an empty place. An id alone, as older apps send it, only matches a meal with one dish. If something else is there by now, that stays: `planned: false`, `kept: "changed"`. A cooked dish always stays: `kept: "cooked"`.
- **A meal is sent whole:** what isn't in the request goes. `id` instead of `variant_id` is a dish that is there already, with its recipe, and its servings and `for_people` unless they are sent too. It's the only way to keep a cooked one. A dish that doesn't change keeps its `id`, and one that does gets a new one.
- **Who eats what:** nobody can be on two dishes, or on one and in `left_out` (`invalid_request`). Ids in `for_people` that aren't members' are ignored, and an own dish for nobody isn't planned. When nobody would eat the shared dish, an own one takes its place, so read the answer. [All rules](portions.md#6-separate-food-for-some-of-you).
- **Next to a cooked shared dish,** `left_out` and who isn't on an own dish change nothing about who eats it: whoever loses an own dish is left out by name.
- **`plan/remove`** takes away the dishes named. Send all of a meal's ids for the whole meal. Without its shared dish, an own dish takes that place, and the others are left out by name. Whoever loses only an own dish is back on the shared one, unless that is cooked.
- **`left_out?`** in a request: ids that aren't members' are ignored, and leaving out everyone leaves out nobody. Older apps send `eaters?` instead (null: everyone), which leaves out the other members of that moment; both at once is `invalid_request`. The same goes for `POST /v1/ai/plan`.
- **A meal that replaces another keeps its time and its cook,** also in `POST /v1/ai/plan`. Undo of a removal sends them. Whoever plans a meal in an empty place cooks it, and so does whoever sets the time of one without a cook with `PATCH`, unless `cook_id` is sent. Planning with a `cook_id` that isn't a member's (any more) saves null; in `PATCH` it is `invalid_request`.
- **One time per meal:** `ready_at` and `no_ready_time` change all its dishes, whichever `id` they are sent to; `cooked` and `cook_id` only that dish. A new own dish has the meal's time.
- Sending `ready_at` clears `no_ready_time`: null goes back to the usual time. `no_ready_time: false` alone keeps the time that is set. A time together with `no_ready_time: true` is `invalid_request`.
- Marking twice keeps the first `cooked_at`.
- **`cooked_amount`** isn't used by the app: [grams come from the ingredients](portions.md#set-by-hand). It is 1 to 50,000 and needs its unit; null takes both away. It belongs to that dish: one that gets a new `id` has none, and Undo of a removal sends it again with `PATCH`. It is for `cooked_servings` (1 to 100). Before the dish is cooked, always send both together, also when it is as many as planned: `to_cook` still moves with the parts, and the grams would be wrong. Taking the amount away then sends null for both. `to_cook` itself doesn't change with them. `cooked: false` takes away both, unless they are sent along.
- **`servings` null or left out** in `POST /v1/plan` means worked out; for a dish sent by `id`, left out keeps what it has. Plans of the AI are always worked out. Send a number only when someone chose it. Dishes planned before this have one, so they count as chosen.
- **`part`** is the caller's own, for one recipe at one meal. It stays when the dish gets a new `id`, and with Undo; for another recipe it doesn't count, and a part of that one takes its place.
- **`cooked: false` can end a dish:** one whose people have all left goes, and an own dish takes the place of a shared one. The answer is then the meal's shared dish, so its `id` isn't the one in the address.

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

## Receipts

Scan, check, save. **All money is whole bani or cents:** `1029` is 10,29. Never add up two currencies. What is shared with other households: [0014](decisions/0014-what-receipts-share.md).

| Address | Sends | Gets | Codes |
|---------|-------|------|-------|
| `POST /v1/ai/receipts` | `request_id`, `today`, `locale?` as for [AI](#ai); `photos` | `Reading` | as [AI](#ai), `too_large` |
| `PUT /v1/receipts/{id}` | The checked receipt, below | `Receipt` | `receipt_exists`, `unknown_product`, `gone` (deleted before: forget it) |
| `GET /v1/receipts?limit=30&before={id}` | | `receipts`: [`ReceiptInList`], newest purchase first; `more` | `gone` (that `before`: start over) |
| `GET /v1/receipts/{id}` | | `Receipt` | `gone` |
| `DELETE /v1/receipts/{id}?pantry=undo` | | 204, also when it was never saved | |
| `GET /v1/products?q=lap&date=2026-10-27` | `date`: the receipt's | `products`: up to 20 of `id`, `name`, `allergens`, `packs`, `ticked_id` | |

### Reading

- **`photos`**: 1 to 4 JPEGs of one receipt as base64, from top to bottom, 6 MB together, at most 2048 px on a side, upright. They have 1 minute to arrive, and one person sends one receipt at a time. `unavailable`: they were too slow or cut off, or you or too many others are sending; send them again. **They can overlap**: tell people to let them, rather than miss a line. We don't keep them (the AI company [may](ai-models.md), for a limited time), so the phone holds them until the receipt is read.
- **Nothing is saved** by reading. Show it for checking.

`Reading` = `is_receipt` (false: "This doesn't look like a receipt", the rest is empty), `shop` (`chain`, `branch`, `country`), `date`, `is_old` (more than a year ago: ask whether the year is right), `time` (`18:42`), `currency`, `total`, `difference`, `saved` (all discounts together), `already_saved` (a `ReceiptInList`, or null), `ticked`, `lines`.

- **`difference`** is `total` minus the lines. Not 0: a line is missing, or a discount for the whole receipt. Say how much. Null without a total.
- **`already_saved`**: same chain, day, time and total. Say who saved it and when, before anyone checks 40 lines.
- **`ticked`**: food ticked on the list around that day that no receipt stands for yet: `id`, `name`, `quantity` + `unit` or `level`. For "This is that one", when the names differ. With another date, ask again with `GET /v1/products`.
- Everything in `shop` and `date`, `time`, `currency`, `total` can be null: ask.

| Of a line | |
|-----------|-|
| `kind` | `item`; `deposit` (SGR); `return`: money given back, with `paid` positive. **Take a return off the sum** |
| `raw_text` | As printed. Send it back unchanged: it is how the line is recognised |
| `product` | `id`, `name`; null: saving makes a new one called `name` |
| `name` | The product's, or for a new one |
| `quantity`, `unit` | `pc` for pieces, else the weight or volume |
| `pack` | What one piece holds, `amount` and `unit`. **Null with `pc`: not known.** Ask "Pack size?" with `packs`, sizes you or others had, and "other". `{"amount": 1, "unit": "pc"}` means sold by the piece. Left null, it is saved without a price per kg |
| `shared_packs` | For the server only: which of these sizes the photo or others gave. Don't show or send it |
| `paid`, `discount`, `discount_label`, `loyalty_card` | `paid` is for the whole line, after `discount` |
| `uncertain` | Belongs under "Check these": the AI isn't sure, the amounts don't fit each other, or the line may be there twice where two photos meet |
| `allergens` | Codes of all that the receipt names, in its text or written out. **Send them back**, whatever product is chosen: the food keeps them |
| `hidden_allergens` | Those of them the product doesn't have: "The receipt says peanuts". After Fix match: the line's `allergens` without the new product's |
| `ticked_id` | Which of `ticked` this is, so it is in the pantry: "Already added from the list". Null: none that we know. Two lines can have the same: ticked "2 l", bought 2 × 1 l |
| `is_food` | False for bags and the like: not for the pantry |

A text this household or others matched before is matched the same way again. When the AI sees something else than the others do, the line is `uncertain`.

### Saving

`id` is a new UUID the phone makes for each receipt. The same id again changes nothing and answers with what is saved, also when the body is different: a saved receipt can't be edited, only deleted. After it was deleted: `gone`.

```json
{"request_id": "…", "save_anyway": false,
 "shop": {"chain": "Lidl", "branch": "Calea Moșilor", "country": "RO"},
 "date": "2026-10-27", "time": "18:42", "currency": "RON", "total": 1028,
 "lines": [
   {"kind": "item", "raw_text": "SMANTANA 20% 400G 8,29 A", "product_id": "…", "quantity": 1, "unit": "pc",
    "pack": {"amount": 400, "unit": "g"}, "paid": 529, "discount": 300, "discount_label": "Lidl Plus",
    "loyalty_card": true, "is_food": true, "pantry": true, "ticked_id": null, "allergens": ["milk"]}]}
```

- **Needed:** `date`, `currency`, `total`, and for a line `paid` and, for an item, `product_id` or `name`. Without them: `kind` item, `quantity` 1, `unit` `pc`, `is_food` and `pantry` true. `country` can be left out with RON.
- **`request_id`** is the reading's. Without it, after a day, or for a second receipt, this one is saved but teaches others nothing. Nor does what somebody changed: a price is shared only with the chain, day, quantity, pack and amounts as read.
- **`allergens`** as the reading gave them, also for another product. `hidden_allergens` may come along.
- **To correct a line,** send another `product_id` (from `GET /v1/products`), or no `product_id` and a new `name`. A name somebody typed is only this household's. Take `packs` and `ticked_id` from the product found. **The line's own `allergens` never change:** the product's are only for working out which of them are now `hidden_allergens`.
- **`pantry: false`** keeps a line out of the pantry. Leave it true for what has a `ticked_id`: the server only adds the amount, never the food twice. Food of the same product or name is found without it; to link another, send its `id` from `ticked`. Returned food isn't taken out.
- **`not_ticked: true`**: "It isn't that one." Nothing links the line to ticked food, whatever its product or name, also not when it is ticked after the receipt. It is more food. Without `ticked_id`: both are `invalid_request`. Left out, it is false.
- **`receipt_exists`:** ask "It looks like this one is saved already", with `error.id`. "Save anyway" sends the same body with `save_anyway: true`.
- **No connection:** keep it and send it later with the same `id`.

`Receipt` = `id`, `chain`, `branch`, `country`, `date`, `time`, `currency`, `total`, `saved`, `difference`, `items` (how many lines are items), `created_by`, `created_at`, `lines`. `ReceiptInList` is that without `country`, `difference` and `lines`.

- **A saved line** has `kind`, `raw_text`, `name`, `product_id`, `quantity`, `unit`, `pack`, `paid`, `discount`, `discount_label`, `loyalty_card`, `is_food`, `not_ticked`, and
- **`unit_price`** per `price_unit` (`kg`, `l`, `pc`), both null when the pack isn't known;
- **`pantry`**: `added`, `from_list` (it was there already) or null.
- **Deleting** leaves the pantry as it is. With `?pantry=undo` what is left of what the receipt added goes too, but not what was ticked on the list, before or after, nor what was bought since. Ask. The prices it gave everyone stay.
- **Throwing away a receipt that may be on its way:** `DELETE` its `id` too. A `PUT` that comes later, also from another phone of the household, answers `gone` and saves nothing. The server remembers the last 100 of these, for 30 days.

## Spending and prices

Money is whole bani or cents, as with [receipts](#receipts). The rules: [architecture.md](architecture.md#prices). `today` is the phone's date, always needed.

| Address | Gets | Codes |
|---------|------|-------|
| `GET /v1/spending?period=month&today=2026-10-30` (or `week`, from Monday) | `currencies` | |
| `GET /v1/waste?period=month&today=2026-10-30&zone=Europe/Bucharest` (or `week`) | `Waste` | |
| `GET /v1/price-changes?today=` | `currency`, `changes`: up to 20 | |
| `GET /v1/products/{id}/prices?today=` | `ProductPrices` | `gone` |
| `GET /v1/list/shops?today=` | `ListShops` | |

**Spending:** one entry in `currencies` for each, never add them up. Empty: no receipts in these six periods.

- `currency`, `periods` (always 6, the oldest first, the last one is now), `previous_so_far`.
- A period: `from`, `to`, `total`, `receipts` (how many), `shops` (`chain`, null when the receipt named none, and `total`; the most first).
- **"8% more than September":** compare the last `total` with `previous_so_far`, which is September until the same day. With 0 there, say nothing.

**`Waste`** ([rules](architecture.md#food-waste)): `currency`, `periods` (6, as with spending), `previous_so_far`, `products` (of the last period, up to 20, what was thrown away most often first: `product` and a sum). `zone` is the phone's time zone, always needed.

- **A sum:** `items` (how many times something was thrown away), `value`, `estimated` (some of the value is: show "~"), `unpriced` (of `items`, those nobody knows a price for: they aren't in the value, so say how many).
- Read it again when `pantry_item` or `receipt` [changes](#live-updates).

**Price changes:** products that cost something else than when the household last bought them (in the last 6 months), at the same chain, seen in a later week. What rose most comes first, what fell most last. A change: `product` (`id`, `name`), `chain`, `bought_on`, `price_unit` (`kg`, `l`, `pc`), `was` and `now` per unit, `percent` (below 0: cheaper), `seen_in` (a Monday). Prices before discounts, so the end of an offer isn't a rise.

**`ProductPrices`** = `product`, `currency`, `price_unit`, `cheapest` (a chain), `since_last` (a change as above, without `product`), `shops`, the cheapest first. No prices: `shops` is empty and the others are null.

| Of a shop | |
|-----------|-|
| `chain` | |
| `now` | Per unit, today. An offer counts for two weeks, then the price before the discount. Null: last seen over 60 days ago |
| `latest` | `week`, `unit_price`, `paid` (one piece, or a kilo or litre of what is weighed), `regular` (before a discount, or null), `loyalty_card`, `pack` (or null) |
| `points` | `week`, `unit_price`: 3 months for the chart, the oldest first. Weeks nobody saw it aren't there |

**`ListShops`**, for what isn't ticked: `currency`, `items` (how many), `priced` (how many have a price anywhere), `cheapest` (a chain), `shops`, `split`.

- **`shops`**, the cheapest first: `chain`, `total`, `priced`, `missing` (ids of list items). Show "≈", and "5 of 6 priced".
- **`total` stands for the same things at every shop:** what a shop has no price for counts at the middle price of the others (half way between the two in the middle). They use **prices with a loyalty card** where that is what was paid: say so.
- **`cheapest: null`**: fewer than two shops know at least half of the prices. Hide the card.
- **`split`**: `saves`, `total`, two `shops` with `chain`, `total`, `items` (ids), and `left_out` (ids). Null when it isn't worth it, under 5 RON (1 EUR) or 5%, or when no two shops have a price for all that the cheapest one has.
  - The two totals add up to `total`. **"Instead of" is `total` + `saves`**, not the cheapest shop's `total`: that one also counts what is in `left_out`, which it has no price for. Say "without soap".
- **The same amount at every shop.** Without one on the list it is one pack, of the size most prices are for, or one kilo or litre of what is weighed. "2" are two of those.
- **A name can stand for several kinds:** "smântână" is also "Smântână 12%" and "Smântână 20%", and each shop counts with its cheapest. So the totals are about what is on the list, not the very same product.

Read them again when `receipt` or, for the list, `shopping_list_item` [changes](#live-updates). Other households' prices change without telling.

## AI

Every address answers within 165 seconds, so let the phone wait a little longer. No answer says which provider or model it came from.

| Address | Sends, besides `request_id`, `today`, `locale?` | Gets | Codes |
|---------|-------|------|-------|
| `POST /v1/ai/recipes` | `request`, `servings?` (4), `eaters?`, `use_pantry?` | `saved`, `recipe`: `Recipe`, `draft`: `title`, `cover_colour`, `content`, `times`; `eaters`, `checks` | |
| `POST /v1/ai/edits` | `variant_id`, `version`, `change`, `eaters?`, `use_pantry?` | `saved`, `version`: `Version`, `changes`: places of new or different `ingredients` and `steps`; `eaters`, `checks` | `gone`, `changed` |
| `POST /v1/ai/variants` | `variant_id`, `version`, `request`, `eaters?`, `use_pantry?` | `saved`, `variant` with its `current`; `eaters`, `checks` | `gone`, `changed` |
| `POST /v1/ai/step-times` | `variant_id`, `version` | `version`: the same `Version`, now with `times` | `gone`, `changed` |
| `POST /v1/ai/nutrition` | `version_ids`: 1 to 30 | `versions`: `id`, `nutrition`: `Nutrition` or null; `left`: how many foods can still be asked about, for an estimate or a weight | `gone` (all of them) |
| `POST /v1/ai/plan` | `meals`: 1 to 28 of `planned_on`, `meal`, `replaces`, `own_dishes?`, on at most 7 days; `request?`, `prefer_favourites?`, `left_out?`, `use_pantry?`, `replaced_variants?` | `meals`, `eaters` | |
| `POST /v1/ai/list` | `text`, `shopping?` | `items` | |
| `POST /v1/ai/receipts` | `photos`: 1 to 4 | A [`Reading`](#receipts) | `too_large` |
| `DELETE /v1/ai/requests/{request_id}` | | `stopped` | |

All `POST`s also `text_too_long`, `ai_refused`, `stopped`, `ai_busy`, `invalid_output`, `ai_unavailable`, `timeout`. There is no other limit on use than `ai_busy`.

- **`request_id`** is a UUID the phone makes for each tap, and keeps until it has an answer. Sent again with the same body it is paid for once: the server waits for the first one, or gives its answer again for a day. After an error it is a new try. With another body it is `invalid_request`.
- **Hanging up** doesn't stop it: what it made is saved, and is in the lists. Ask again with the same `request_id` for the answer.
- **Stop:** `stopped: true` means nothing of it is saved, now or later; the id stays `stopped`, so a new try needs a new one. `false`: it was done already and is saved; send the request again for the answer. The provider may still charge for a stopped one.
- **`today`** is the phone's date. **`eaters`** are member ids, null for everyone; their allergies decide. A plan takes [`left_out`](#meal-plan) instead. **`use_pantry`** is true unless sent.
- **In an answer,** `eaters` are the ids it was made for, and `checks` are only [theirs](#allergies). A saved `Version` has everyone's.
- **`saved: false`**: it goes against an eater's allergy, so nothing was saved, and what would have been is null. `checks` says why, with the `text`, as the content isn't there to look a place up in. Only a new recipe's is, in `draft`.
- **`version`** is the number on the phone's screen. When there is a newer one: `changed`, and nothing is paid.
- **Step times** are for a version with `times: null`, and make no new one. If it has them by now, those are the answer and nothing is paid. When two people ask at once, both get what was saved first.
- **Nutrition** asks about the foods of these versions that nobody in the household has asked about, or not about the unit they are measured in, at most 40 in one request, and changes nothing in the recipes. When there are none, those are the answer and nothing is paid. With `left` above 0 ask again, with a new `request_id`, but only while it gets smaller: the AI may skip a food every time. `locale` is taken for the language of the recipes. Versions that are gone aren't in the answer. Send it only on a tap, where `can_ask` is true.
- **`change_note`** of a new recipe is `Written from "…"`, which the app translates.

**`meals` of a plan**, in the order they were asked for: `planned_on`, `meal`, `planned`, `kept`, `id`, `variant_id`, `title`, `checks` (empty for a meal that stayed as it was), `dishes`.

- **`replaced_variants?`**: up to 100 variants that shouldn't come back, for a plan asked for in several requests. Each names what all of them replace, as the server sees only what is in the plan now. They are treated like the dishes that `replaces` names: not wanted, and not offered as saved recipes. Ignored: those still in the plan, and ids that aren't the household's (any more).
- **`own_dishes?`** of a meal: up to 2 of `for_people` and `request?`, their wish. Not together with `eaters`. Nobody can be in two, or in one and in `left_out` (`invalid_request`). `replaces` works as in [`POST /v1/plan`](#meal-plan).
- **`dishes`** are only there for a meal asked with `own_dishes`, when it's planned or kept for an allergy: `dish`, `id`, `variant_id`, `title`, `eaters`, `checks`. `id`, `variant_id` and `checks` of the meal are those of the shared dish; with `allergy`, `title` and `checks` are of the dish that is in the way, and the ids are null.
- **Such a meal is planned whole or not at all.** The other meals are saved.

| `kept` | Means |
|--------|-------|
| null | It is `planned`, with `id` and `variant_id` |
| `changed` | Someone changed the meal, or deleted the recipe meanwhile |
| `cooked` | It is cooked already, or one of its dishes is |
| `allergy` | What the AI wanted goes against someone's: `title` and `checks` say what. A meal with `own_dishes` also stays when nobody is sure (`unsure_allergens`): then the reason is in `unchecked` and `conflicts` can be empty. Without them such a meal is planned, with its `unchecked` as the warning |
| `failed` | A dish is missing, because the AI left it out, gave one that can't be used or didn't finish it. The other meals are saved. Without `own_dishes` in the request the AI was asked for it once more, and when no meal at all came back the request fails with `invalid_output`. Asking for this meal again is a new request, with a new `request_id` |
| `too_many` | Only with `own_dishes`: with this day the request would have more than 28 dishes, or an earlier day was left out for that. Ask for the rest in another request |

**`items` of a list** aren't saved: show them first. `name`, `is_food`, `action` (`add`, `used`, `thrown_away`, `set`), `quantity` + `unit` or `level`, `expires_on`, `expiry_estimated`, and `product`: `id`, `name`, `default_unit`, `score` (0.5 to 1), or null when the catalogue has nothing close. With `shopping` every action is `add`, and household goods come too, with `is_food: false`. Send `is_food` on to `POST /v1/list`.

## Photos

A photo is sent first and then put to use, such as [on a recipe](#photos-on-recipes). Design: [recipe-photos.md](recipe-photos.md#3-storage).

| Request | Sends | Answer | Codes |
|---------|-------|--------|-------|
| `POST /v1/photos?id={id}&kind=recipe` | The JPEG itself as the body, no JSON | `Photo` = `id`, `kind`, `width`, `height` | `too_large`, `no_space` |
| `GET /v1/photos/{id}` | | The JPEG | `gone` |
| `GET /v1/photos/{id}?size=small` | | At most 400 px on the longer side, for lists | `gone` |
| `DELETE /v1/photos/{id}` | | 204: it is off everything, and nobody can open it any more | |

- **`id`** is a new UUID made on the phone. The same id again is the same photo: the first picture stays, whatever comes after. Never use an id for another picture, also not after deleting it: the backup may keep the first one.
- **The picture:** baseline JPEG in sRGB or grey, at most 4 MB and 2048 px on a side, stored upright. Refused with `invalid_request`: anything else, progressive JPEG, one stored in more passes than it has colours, and a picture that only its metadata turns. The server writes it anew, without metadata.
- **Turn the colours into sRGB before sending.** A Display P3 JPEG, as iPhones make, is accepted too, but its profile is dropped with the metadata, so its colours come out duller.
- **It has 2 minutes to arrive.** `unavailable`: it was cut off or too slow, or 2 others of yours, or 8 in all, are arriving. Send it again.
- **A picture never changes,** so keep what you have loaded, under its id. Answers are `no-store`.
- **Keep your copy until the photo is in its place.** One that nothing shows may be deleted after a day. If its place then answers `gone`, send it again.
- `photo` sends no live update; what shows it does.

### Photos on recipes

`StepPhoto` = `id`, `step` (from 1; null: Other photos), `caption`, `width`, `height`, `created_by`, `created_at`. In the order to show them, Other photos last. Every `Version` has its own.

| Address | Sends | Gets | Codes |
|---------|-------|------|-------|
| `POST /v1/variants/{id}/photos` | `photo_id`, `version_id`: the version it was taken for, `step?`, `caption?` | `version_id`, `photos` of the newest version; the variant's own `cover_photo_id` | `gone` |
| `POST /v1/variants/{id}/photos/move` | `photo_id`, `version_id`: the newest, `step` (null: Other photos) | the same | `gone`, `changed` (a newer version, or the step has 5) |
| `POST /v1/variants/{id}/photos/remove` | `photo_id` | the same, without it in any version or as this variant's own cover | `gone`, `changed` (no other variant and no other cover shows it: delete it instead) |
| `PATCH /v1/photos/{id}` | `caption`: one line, up to 120 characters, or null | `id`, `caption` | `gone` |

- **Adding is never refused for its place.** With 5 on the step, 60 in the variant, or no such step any more, it goes to Other photos: look in the answer. Sent again, it changes nothing.
- **`gone` when adding or as a cover:** send the photo again, then ask again. `gone` once more: the recipe or variant was deleted.
- **A cover** is any photo of the household, also one on a step. A variant without its own shows the recipe's. **`replaces`** is the `cover_photo_id` of this recipe or variant itself, as last read: null for a variant that shows the recipe's. If there is another by now: `changed`, and that one stays.
- **Moving a photo from one use to another:** put it in its new place first, then take it out of the old one. In between nothing shows it, and the clean-up may delete it.
- **Line breaks** and control characters in a `caption` become spaces.
- **Nothing to do when a recipe changes:** a new version, a restored one and a new variant come with their photos ([rules](recipe-photos.md#when-the-recipe-changes)).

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
| `shopping_list_item`, `pantry_item`, `meal_plan_entry` | The list, the pantry, the plan (also when someone's part is another now) |
| `recipe` | The recipes: one of them, a variant, a version or a photo was added, changed or deleted, or there are new estimates for their `nutrition`. The plan too: `parts` follow the calories |
| `member` | The household: someone joined, left, or changed their name, diets, allergies or portion. The plan too, for `parts` and `to_cook` |
| `household` | The household: someone changed the usual meal times |
| `receipt` | The receipts: one was saved or deleted. Spending too |

- Ignore a `table` you don't know. A new name for the household sends nothing.
- **When it ends, connect again** after a second, then less often. The answer to that says why: `not_signed_in`, `no_household`, or `unavailable` while the server can't hear of changes.
- 10 streams per user; one more ends the oldest.
