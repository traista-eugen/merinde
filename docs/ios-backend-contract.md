# What the iOS app relies on from the backend

For the Go backend ([#92](https://github.com/traista-eugen/merinde/issues/92)), as of #14. The rules themselves are in [architecture.md](architecture.md);
this lists what the app assumes and is easy to miss. Written before the move, and kept for the reasons behind the API: the app's calls
are now in `ios/Merinde/**/API*Service.swift` and `ios/Merinde/API/`.

The endpoints that replace these calls: [api.md](api.md). The two limits on ticks at the end are gone there: each tick is answered by itself, and more than 200
is `too_large` instead of a refusal.

## Calls

- Functions: `recipe-generate`, `recipe-edit`, `recipe-variant`, `meal-plan`, `pantry-parse`.
- RPCs: `create_household`, `join_household`, `create_invite`, `change_pantry`, `undo_pantry_changes`,
  `edit_pantry_item`, `plan_meals`, `add_to_shopping_list`, `tick_shopping_items`.
- Direct table reads: `member`, `household`, `invite`, `pantry_item` (with `product`), `pantry_event`,
  `recipe` with variants and each variant's newest version, `recipe_version`, `meal_plan_entry`, `shopping_list_item`.
- Direct table writes. These have no function today, so they need endpoints:
  - `member`: display_name, diets, allergies (own row only)
  - `recipe_variant`: name, is_favourite, delete. `recipe`: delete. `recipe_version`: insert (restore)
  - `pantry_item`: delete. `meal_plan_entry`: delete by ids, `cooked_at` set or null
  - `shopping_list_item`: insert (restore, with the old id), quantity + unit, delete by ids, delete by ids *only if still ticked*
- Reads carry no household filter: Row Level Security does it, and it stays in the Go backend
  ([backend.md](backend.md#who-sees-what)). Every request must run as the user's role.

## Errors the app tells apart

- AI functions, body `{ "error": code }`: `invalid_output` = answer unusable; `timeout` or 504 = interrupted;
  409 `changed` = someone else changed it; 400 = refused; 401 and 403 = signed out; the rest = unavailable.
  So don't use 403 for anything a signed-in member can meet, except having no household.
- Household RPCs, by SQLSTATE: 23505 already in a household, P0002 invalid invite, 42501 not allowed.
- `tick_shopping_items`: 42501 and 22023 mean "never": the app then DROPS the unsent ticks. Any other error keeps
  them and retries every 20 s. A temporary fault must therefore never look like a refusal.
- `recipe_version` insert: 23505 (number taken) makes the app try once more with the next number.
- Renaming or favouriting a variant that is gone must be an error, not a success that changed nothing.
- Saving diets and allergies must return the stored row; the app compares it and shows an error if it differs.

## Behaviour to keep

- **Null and missing differ.** `edit_pantry_item`: only sent keys change; `expires_on: null` = back to the estimate.
  `plan_meals` and `meal-plan`: `replaces: null` = "I see an empty slot"; it is always sent.
- **Dates** are the phone's `YYYY-MM-DD` (`today`), never the server's day. Timestamps may have milliseconds.
- **Ids** come in either case: lower for eaters, variants and `replaces` in the AI functions' bodies, upper almost
  everywhere else (the RPCs too). Compare them as UUIDs, never as text.
- **Plan:** an entry never changes its recipe; a new choice is a new entry id. A meal is replaced only if the entry
  is still the one in `replaces`, else it comes back in `kept`. Blocked meals (allergies) aren't saved.
- **`add_to_shopping_list`** raises the amount to what is asked, never adds up; returns `id, added, previous_quantity`,
  which is what Undo uses.
- **Ticks:** `at` and `sent_at` by the phone's clock, the server uses only the difference (0 to 30 days). Per item the
  last change wins by when it was made. The first ticker is kept. Unknown item ids are skipped, not an error,
  because offline ticks may be for items that were cleared.
- **Tick to pantry** happens only on a real change unticked -> ticked, in the same transaction, one lock per household.
  Unticking never takes back what was used. See [Ticked food in the pantry](architecture.md#ticked-food-in-the-pantry).
- **Categories** come from triggers (`private.food_category`, keyword table with strong words): the app gets `category`
  on products and list items, groups the list by it, and needs the exact value `non_food`. They also drive the
  estimated expiry (`category_shelf_life`), also set by a trigger. Without them there are no aisles and no estimates.
- **`change_pantry`** is idempotent by batch id, and Undo works by the same id. It returns one row per changed item,
  and the app uses their number.
- **Restore a version** copies `content` as raw JSON. The app may not know every field, so nothing may be dropped.
- **Live updates:** events only say which table changed, filtered by household; the app then reads the table again,
  and reads all three on every (re)connection. Any push channel will do if it says "connected" and "table X changed".
  Deletes must be reported too. An SSE stream would fit.
- **Auth:** the SDK also keeps the session in the Keychain and refreshes it; Apple sign-in sends an ID token and a
  nonce. The app knows the code `email_not_confirmed`, and 429 or 5xx as "unavailable".
- No answer may say which provider or model wrote it.
- Receipt link for #16: `pantry_event.shopping_list_item_id` set and `receipt_line_id` null = bought by ticking, not yet
  on a receipt. Match those first and set `receipt_line_id`; don't add the food again.

## Tests worth porting

`supabase/tests/database/`: `ticks_to_pantry`, `shopping_list`, `add_to_shopping_list`, `isolation`, `integrity`, and the
meal plan and pantry ones. The race checks were throwaway scripts: three connections ticking the same 20 items in
opposite orders must give 20 pantry items; the same for 14 meals planned by two members.

## Known limits

- The app sends all unsent ticks in one call and the backend takes 200. More than 200 items ticked offline would be
  refused and dropped. Split them in the app, or accept more.
- Ticks sit in one call: one invalid tick refuses them all.
- "cepe" and "ceapă" don't match as the same food (trigram matching, no plurals).
