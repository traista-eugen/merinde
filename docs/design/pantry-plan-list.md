# Pantry, plan and list screens

_Approved by the user 2026-10-28. Stories: [#8](https://github.com/traista-eugen/merinde/issues/8)–[#15](https://github.com/traista-eugen/merinde/issues/15), [#29](https://github.com/traista-eugen/merinde/issues/29), [#32](https://github.com/traista-eugen/merinde/issues/32), [#33](https://github.com/traista-eugen/merinde/issues/33), [#35](https://github.com/traista-eugen/merinde/issues/35), [#36](https://github.com/traista-eugen/merinde/issues/36), [#37](https://github.com/traista-eugen/merinde/issues/37), [#39](https://github.com/traista-eugen/merinde/issues/39), [#40](https://github.com/traista-eugen/merinde/issues/40). Build days: 31 Oct – 1 Nov. AI states follow [design-system.md](design-system.md#ai-action-states)._

## Pantry (tab root)

| | |
|-|-|
| Title | "Pantry", large serif; `.searchable` |
| Toolbar | Household button, `+` → Update pantry |
| Sections | Always sorted by expiry ([#9](https://github.com/traista-eugen/merinde/issues/9)): **Use soon** (expired or ≤ 2 days, header in Saffron), **This week**, **Later**, **Staples**, **Out** (quantity 0, collapsed) |
| Row | Name (Headline), quantity (Meta, Figures: "6", "500 g", "about half"), expiry pill on the right |
| Expiry pill | Expired → Beet "Expired"; ≤ 2 days → Saffron "Today", "Tomorrow", "2 days"; later → neutral "5 days", "12 Nov". Estimated dates start with `~` and VoiceOver says "estimated" |
| Swipe ([#32](https://github.com/traista-eugen/merinde/issues/32)) | Leading: Used up (Herb). Trailing: Thrown away (Beet), Amount (sets a new quantity). Every change is saved with its reason: bought, cooked, used, thrown away |
| Staples ([#33](https://github.com/traista-eugen/merinde/issues/33)) | Items in rough mode show a three-part control instead of a quantity, in every section: Have (Herb) / Low (Saffron) / Out (Beet). Section header button "Add 2 to list" puts all rough food that is low or out on the list, unless another row has more of it; without a Staples section the button is on top. Cooking never subtracts from them |
| Tap | Item |
| Built so far | The list, sections, pills and search ([#8](https://github.com/traista-eugen/merinde/issues/8)). Swipes, Undo and the collapsed Out section came with [#32](https://github.com/traista-eugen/merinde/issues/32), the item page with [#9](https://github.com/traista-eugen/merinde/issues/9). Food that ran out shows once in Out and goes from there when there is more of it. The Have / Low / Out control and "Add 2 to list" came with [#33](https://github.com/traista-eugen/merinde/issues/33): the button counts low and out staples that aren't on the list yet and goes away when there are none; toast "Added 2 to the list · Undo". From text size xxLarge the control goes under the name. With VoiceOver the levels are actions of the row. Estimates two weeks or more away show as "~3 weeks", "~5 months" |
| Empty | `ContentUnavailableView`: refrigerator, "Nothing here yet", "Type or say what you have, or scan a receipt after shopping.", Update pantry |

## Update pantry (sheet, medium → large)

One field for adding and correcting ([#8](https://github.com/traista-eugen/merinde/issues/8), [#32](https://github.com/traista-eugen/merinde/issues/32)).

| | |
|-|-|
| Field | Multi-line, focused, placeholder "6 eggs, out of milk, threw away the yogurt…" |
| Mic | Tap to dictate (on the phone, [how](../architecture.md#ios-app)); while listening: `mic.fill` in accent, rings that follow the voice, live text in the field, "Listening… tap to stop". When it can't listen, one Beet line says why and what to do |
| Scan row | "Or scan a receipt" above the action. Barcode ([#17](https://github.com/traista-eugen/merinde/issues/17)) and Expiry date ([#18](https://github.com/traista-eugen/merinde/issues/18)) join it when they are built |
| Action | "Read items" (`.borderedProminent`) → Review changes |

Built so far: the field, mic, "Read items" and "Or scan a receipt" ([#16](https://github.com/traista-eugen/merinde/issues/16)); the sheet opens at full height.

## Review changes (pushed inside the sheet)

| | |
|-|-|
| Working | Skeleton rows; "Reading your list…"; Stop |
| Row | Name (matched product), detail line, and a tag that says what will happen: **Add 6** (accent), **New amount**, **Used up** (Herb), **Thrown away** (Beet, with its value: "3,49 RON wasted"). Tap the tag to change it |
| Added items | Quantity + unit and expiry ("~4 days") are editable; "Read from label" per row |
| Unsure match | Saffron "Which one?" with the choices inline |
| Action | "Apply 4 changes" → sheet closes, toast "4 changes · Undo" |
| Failed | "Couldn't read that. Your text is still here." Try again. Back keeps the text |

Built so far ([#8](https://github.com/traista-eugen/merinde/issues/8), [#32](https://github.com/traista-eugen/merinde/issues/32)): the text on top; each row has its tag (a menu), its amount or "All of it", and for added food its expiry; these open an editor. Corrections show "Was: 500 g", or "Which one?" when several foods fit or only one with another name, which shows what was said and offers "Not in the pantry". Part of a food without an amount ("200 ml of milk" and there is "Have") becomes "New amount". Food that isn't in the pantry says "It isn't in the pantry. Pick it…" and is left out of the count. A new name drops the match; a picked date is no longer an estimate. Only additions: the button says "Add 3 items". Back stops the reading and keeps corrections until the text changes. When someone changed the pantry meanwhile, the rows are matched again and nothing is saved until the next tap. The value of wasted food comes with prices ([#20](https://github.com/traista-eugen/merinde/issues/20)).

## Item (pushed)

| | |
|-|-|
| Header | Name (Title serif), product category |
| Allergens | "Contains milk and peanuts": the product's, and those a receipt named |
| Quantity | Value + unit with a stepper; or Have / Low / Out for staples |
| Track roughly | Toggle: switches the item to have / low / out ([#33](https://github.com/traista-eugen/merinde/issues/33)). Off asks for the exact amount, starting with the last one, else empty in the unit it had |
| Expiry | Date; "Estimated from the product type" when estimated; "Read date from label" button ([#18](https://github.com/traista-eugen/merinde/issues/18)) |
| History | Latest changes with reasons: "Ticked on the list by Ioana · Mon", "Cooked: −200 g · Tue", "Thrown away · Wed" |
| Product | Nutrition per 100 g (if known), Price history → Product page |
| Actions | Used up, Thrown away, Delete (confirm) |

Built so far ([#9](https://github.com/traista-eugen/merinde/issues/9), [#32](https://github.com/traista-eugen/merinde/issues/32)): amount, allergens, expiry, history, Used up, Thrown away and Delete ("For food that was never there."), and "Prices" → Product page for a product we know ([#20](https://github.com/traista-eugen/merinde/issues/20)). The stepper moves by 1 piece, 10 / 50 / 100 g or ml, or 0.1 kg or l; tapping the amount opens a sheet with the number, unit and "No exact amount". "Remove the date" brings the estimate back.

## Cooked it (sheet, medium)

From the recipe page ([recipes.md](recipes.md#cooked-it-sheet-medium)). Servings stepper (starts at the recipe's current servings; for a planned meal the number is kept with it, for [who takes how much](recipes.md#who-takes-how-much)); one row per ingredient with "−500 g → out" and a check to skip; staples are listed as skipped; "Subtract from pantry"; toast "Subtracted 6 items · Undo". Items that reach zero move to **Out** ([#10](https://github.com/traista-eugen/merinde/issues/10), [#30](https://github.com/traista-eugen/merinde/issues/30)).

## Use soon (pushed, from a reminder)

Opened by the expiry notification ([#39](https://github.com/traista-eugen/merinde/issues/39)).

| | |
|-|-|
| Title | "Use soon", large serif; "Pick what to cook with." |
| Rows | Food that expires within 2 days, each with a check (on by default) and its expiry pill. Expired items come last, unchecked, and offer "Thrown away" |
| Empty | "Nothing to use soon": someone may have used it since the reminder was planned |
| Actions | "Plan a meal with these 3" (opens Plan setup with them required), "Write a recipe with these" (New recipe, prefilled: "Something with spinach and dill"). |

## Reminders

| | |
|-|-|
| Expiry notification | Title "Use soon: spinach and dill"; body "Tomorrow: spinach. Friday: dill. Tap to plan a meal." Names 3 foods, each once with its earliest date, then "2 more". Actions: Plan a meal (Plan setup with them), Remind me tomorrow (same time, together with what tomorrow's already lists). Tap → Use soon |
| Evening nudge | Only when nothing is planned for tomorrow: "Nothing planned for tomorrow" / "Plan the next few days? 4 things in the pantry expire this week." Tap → Plan |
| Settings | Household sheet → You → Expiry reminders: on/off, When (the day before, 2 days before), Time (18:00); Evening nudge on/off (on) and time (20:00). Per member, on this iPhone. Says so, with Open Settings, when notifications are off for Merinde, and with Allow notifications when iOS hasn't asked yet; until then the Household sheet shows "Not allowed yet" and no time |
| Asking | iOS asks for permission once: after adding food with an expiry date, or when changing these settings; never when the app opens |
| Sending | The phone schedules them itself for the next 14 days, again each time the pantry changes or the app opens; no server and no paid Apple account. What others change shows after this phone opens the app |

## Plan (tab root)

Plans the next 1–7 days ([#11](https://github.com/traista-eugen/merinde/issues/11)).

| | |
|-|-|
| Title | "Plan", large serif; under it the range "Thu 30 Oct – Sat 1 Nov · 6 meals", or "Nothing planned yet" |
| Use soon strip | Chips of pantry items expiring within the planned days; tap → Item |
| Setup (no plan) | Card: **Days** stepper (1–7, default 3, shows the date range); **meals grid**, one row per day with Breakfast / Lunch / Dinner toggles (lunch and dinner on; remembered per weekday). Today's meals that are over (breakfast after 11, lunch after 16, dinner after 23) are dimmed. Chips instead of a grid with very large text; **Who's eating** (member initials, all on); **Prefer favourites** toggle ([#31](https://github.com/traista-eugen/merinde/issues/31)). Button "Plan 6 meals". From Use soon: a **Cook with** row of chips, each with × |
| Working | Skeleton meal cards per day; status line from real data: "Planning 3 days… spinach, dill and chicken first. Nothing with nuts for Mihai."; Stop. A long plan comes in parts of whole days, the first ones first: each day shows as soon as it is there, and the status line counts the days that are left. Stop keeps the days that are done. Planning goes on in other tabs; a toast says when all of it is ready, or else "Not all meals are planned" (with ": allergy warning" when that is why), also for days that still wait or were refused. When someone else changed some meals, or cooked them, that follows in the same toast: "Not all meals are planned. Someone else changed 1 meal. It stays." |
| Ready | Summary "Uses all 4 items expiring this week"; missing card "11 missing for 3 days" with the first names + Add to list ([#12](https://github.com/traista-eugen/merinde/issues/12)), merged with what's already on the list; then "On the list" until something more is missing; then one section per day |
| Day section | Day name (Name serif), day totals "~1,850 kcal · 86 g protein", for one serving of each dish: "… per person" ([your own total](#your-part-of-a-dish) instead for someone with a calorie goal), or a line per group of people who eat the same that day, "For you and Mihai: …"; "lunch: calories not known" when a dish has no numbers, "some ingredients aren't counted" when one is incomplete ([#37](https://github.com/traista-eugen/merinde/issues/37), [rules](../nutrition.md#per-day)), "Plan this day again" button; meal rows: cover tile, meal label, recipe name, "uses spinach, dill" (Saffron), "May go off before Friday: chicken" (only estimated, so not bought again), pantry pill (not when the meal is over) |
| When to start ([#111](https://github.com/traista-eugen/merinde/issues/111)) | Under the recipe's name, in accent: `clock` "Start 17:10 · ready 19:00", with the day if it's an earlier one; grey "No set time" for a meal that turned the usual one off; nothing when there is no usual time. "About" without step times. Leftovers ([#57](https://github.com/traista-eugen/merinde/issues/57)): "From lunch · just reheat". Who cooks stands next to the meal: "DINNER · ANA". Tap the time to change it. Nothing on a cooked meal. In the row's menu: Start cooking, Ready by…, Who cooks |
| Meal row | Tap → Recipe (that variant). Swipe or long press: Plan this meal again, Pick a saved recipe (favourites first), Remove (Undo). Only that row becomes a skeleton. Cooked meals show "Cooked" and are never planned again |
| From a recipe | More → **Add to plan**: day, meal and a servings stepper: "Everyone's portions together" until someone picks a number, here or on the recipe's page. Only a picked number is sent, so otherwise the servings follow the portions later too; says what it replaces. For everyone but those left out of the recipe by hand: "Not eating: Mihai" with Undo. The household is read first; when that fails nothing is saved: "Couldn't save the change" |
| Someone else changed it | Their meal stays; toast "Someone else changed 1 meal. It stays." One they cooked: "1 meal is cooked already. It stays." |
| Diets | Plans respect everyone eating; allergens are checked in code before the plan is shown ([#28](https://github.com/traista-eugen/merinde/issues/28)). A meal that breaks one isn't planned: Beet card "Not planned: Thursday, dinner" with the reason, Plan another, "Mihai isn't eating", Dismiss. Picking such a recipe by hand asks "Plan it anyway?", and its row keeps the warning. So it does when someone joined meanwhile who can't have it, and the row of a meal planned before they joined warns too. It asks too when the app can't be sure about an allergy of someone eating. Above the days, one Saffron card "Check this yourself" names those recipes and allergies: "Soup and Pie: kiwi (Mihai)". An allergy that more than half of the dishes have, and more than 3, is said once: "kiwi (Mihai): all 43 dishes", or "kiwi (Mihai): 30 dishes", with "Which dishes" to open the names. Whose allergy it is and which one always show. A recipe changed for someone is a dish of its own, named with its variant when both are planned: "Soup (Without eggs)". Each meal has its pill "check: kiwi (Mihai)" |
| Toolbar | Household button; More: Change days (the setup as a sheet; planned meals are locked, only empty ones are planned), Plan again (asks first), Clear plan (asks first; Undo brings cooked meals back as cooked) |
| Failed | Card above the days: "Couldn't plan 6 meals", the reason, "Nothing in the plan changed.", Try again: exactly the same request, so nothing is planned twice. When a later part of a long plan fails: "Couldn't plan 6 meals", the reason, "What was planned before stays. This is about Fri 2 Jan – Sun 4 Jan" (those days may still show their old meals). Try again asks only for those. Planning another meal meanwhile doesn't lose them: the card is back after it. When the AI refused a part, "Plan the rest" goes on without it, and a card keeps saying which days stay empty and why, until it is dismissed or they are planned, by someone else too. When a part was saved and only its answer got lost, its meals don't count as failed: a waiting meal that holds other dishes than those it was to replace is done |

## Ready by (sheet, large)

_Approved 2026-12-29 ([#111](https://github.com/traista-eugen/merinde/issues/111)). Rules: [cooking-times.md](../cooking-times.md#2-ready-by). Built._

| | |
|-|-|
| Opens | From a meal's menu or its start time in the plan; from a recipe, with day and meal on top; what it replaces and whose allergy it breaks stay in sight above the button; at the accessibility text sizes they scroll, the allergies first, right under the title. With "Allergy warnings may be out of date" when they may be, as in Add to plan. The time and the cook of the meal it replaces stay until others are picked. The servings are everyone's portions together, unless someone picked a number on the recipe's page (Add to plan has a stepper). Opened from a planned meal, the recipe changes that meal, and another variant starts at its day and meal |
| Title | "Ready by…", the recipe and day under it, × |
| Choice | Segmented: Usual time, Another time, No set time. Another time shows the time wheel, in steps of 5 minutes. Without a usual time for that meal, that choice is missing and Another time is selected |
| Start | Card: "Start at 17:10", "It takes 1 h 40 min; you work for 25 min of it. Plus 10 minutes to spare." An earlier day is named: "Start Thursday at 21:00". At night: "The reminder comes at 20:00 the evening before." or "…at 20:00 that evening." |
| Too late | "If you start now, it's ready at 19:40", "You chose 19:00. There won't be a reminder." With another day it says so: "…it's ready Friday at 0:30". Start now opens [cooking mode](cooking.md); it doesn't save the time |
| No step times | "Start at about 17:50" and Add step times |
| Who cooks | Chips with the members, not when there is only one; whoever sets the time until someone is picked. "The cook's phone gets the reminder. If you pick someone else, their phone finds out when they open Merinde." |
| No set time | "Without a time there's no reminder." |
| Action | Save; from a recipe Add to plan. The first time it asks for notifications |
| Notifications off | One line in the plan: "The plan shows when to start, but the phone won't remind you." Turn on (opens Settings if it was refused before) |

**Usual meal times** (Household sheet): a row per meal with its time and a switch, all off at first. "Without a time there's no reminder. You can set another time for one meal in the plan." "The times are the same for the whole household, and anyone can change them." Under Reminders: "When to start", on this phone only.

## Your part of a dish

_Approved 2026-12-29 ([#132](https://github.com/traista-eugen/merinde/issues/132)). Rules: [portions.md](../portions.md#5-your-calorie-goal). Built ([#60](https://github.com/traista-eugen/merinde/issues/60), [#132](https://github.com/traista-eugen/merinde/issues/132))._

| | |
|-|-|
| First time | Household sheet → You → Daily calories: "How much of the food is yours". Says that only you see the goal, that the others see your portions and over several meals can work it out fairly closely, that the AI only gets whether a dish should be light, medium or hearty, and that you can delete it, with encrypted backups usually keeping it for about 3 months more. "I'm over 18 and I agree", Not now |
| Daily calories | The number with a stepper (steps of 50; tap to type), "Between 1,200 and 4,500. The app doesn't suggest a number."; By meal: each share with its calories, tap to change them together, in steps of 5%, saved when they make 100%; How it's worked out; "Turn off and delete the goal" (Beet, asks first, and says the same about backups). What is typed isn't replaced by an answer, and nothing is saved any more once the goal is to go. The app switcher doesn't show the page |
| Plan | Under the recipe's name, in accent: "Your part: 1¼ · ~600 kcal". Next to the day, with a lock: "~1,300 of 2,000 kcal". Without a goal both stay as they were. The calories are for the planned servings |
| Recipe from the plan | Card **Your part**: "1¼ servings", "about 350 g of raw ingredients", "about 600 kcal", a stepper in quarters for this meal only, and "Back to 1¼ servings" once it was changed (not on a cooked dish: the server keeps what it was then, and the app doesn't know that number). It shows without a goal too, with calories when the recipe has them. Under it, with a lock and only with a goal, your day meal by meal. Above it, under the servings, [everyone's part and what is left](recipes.md#who-takes-how-much) |
| Who takes how much (sheet) | Portion and about how many grams per person, and what is left. Nothing to weigh or type. Never calories or goals: this sheet is for the whole table |
| Doesn't fit | "Even ½ serving is about 700 kcal.", on the card in place of "about 700 kcal". No colour, no warning sign |
| Offline | Everything stays to read; the steppers are off, with "Needs internet" |
| Colours | Never Beet or Saffron for calories, over or under |

## Separate food

_Approved 2026-12-29 ([#133](https://github.com/traista-eugen/merinde/issues/133)). Rules: [portions.md](../portions.md#6-separate-food-for-some-of-you)._

| | |
|-|-|
| Plan | The shared dish looks as it does today; a name next to "DINNER" is always the cook. Under it, in the same meal, a row per own dish: initials and "ONLY IOANA", its recipe, start time and pantry pill. A variant says what differs: "Same dish, without the sausages". When someone else cooks: "ONLY IOANA · ANA COOKS". VoiceOver says who eats each dish, the shared one too |
| Who eats what (sheet) | From the meal's menu: each person with their dish, their allergies in Beet, their diet, and a pill when their dish isn't safe for them or nobody could check it. Tap a person → Something else for them. Who joined after a dish was cooked has "Nothing: it was cooked before they joined" |
| Keep them apart | Beet card in that sheet and on the recipe: "The dish for Ioana has nuts, and Mihai is allergic. Use other spoons and another board." Saffron "Check: may contain nuts" when the check can't be sure. On the plan's row a pill: "keep apart: nuts (Mihai)". When a dish's recipe isn't on the phone and someone else at the table has an allergy: "The dish for Ioana can't be checked" |
| Something else for Ioana (sheet) | Same dish, changed (first); A saved recipe; A new one. What should be different, in words. "The AI keeps to their diet and allergies." Write the variant; Not eating at home; for someone with an own dish also "Back to the shared dish"; "The same as Ioana" when someone else has one. A dish that breaks an allergy of theirs isn't saved, and one that may asks first |
| Remove | From the shared dish: The whole meal, or Only this dish. From someone's own, cooked or not: asks first when the shared one may not suit them, or its recipe was deleted. Undo brings the whole meal back, unless someone else changed it |
| Not planned | Also for a meal without own dishes. A card with the meals and why: "The plan came back incomplete, so nothing changed there." (Try again), or they were too many for one request (Plan now; only when the server says so). They are asked for with the same people, the food from Use soon that no other dish uses by then, and the wishes the setup has now. When a dish with a wish breaks an allergy: "The wish for Mihai: “with nuts”. You can change it in Eats separately." Tap it → the page. "Plan another" then sends the new wish |
| Plan setup | Row "Eats separately", with the names → a page: a switch per person, their diet and allergies, the meals, and what they'd like; with someone already on, also "The same as Ioana". It starts at dinner. A meal that has 2 separate dishes can't be picked for a third person. Remembered on this phone |

## List (tab root)

| | |
|-|-|
| Title | "List", large serif |
| Toolbar | Household button; More: Share as text, Clear ticked (asks first) |
| Add field | Top of the list: "Add items…" with mic; same parser as the pantry ([#13](https://github.com/traista-eugen/merinde/issues/13)). Return adds and the field is ready for the next; "Adding “…”…" shows under it meanwhile. When it can't be read: a card with the reason, Add as written, Try again, Dismiss |
| Offline ([#36](https://github.com/traista-eugen/merinde/issues/36)) | Saffron banner under the field: "Offline. Ticks are saved on this phone and sync when you're back online." The list opens from the local cache; ticks made offline show a sync icon until sent; the add field says "Needs internet"; conflicts resolve per item, last change wins |
| Cheapest shop card | "Lidl ≈ 87,90 RON", "Cheapest · 7 of 8 priced", and "Kaufland and Lidl together save 6,10 RON" when a split passes the threshold → Compare shops ([#15](https://github.com/traista-eugen/merinde/issues/15), [#35](https://github.com/traista-eugen/merinde/issues/35)). Hidden when fewer than 2 shops have prices for at least half of the items anyone has a price for, when the prices can't be read, and offline once the list has changed. Asked for again after the ticks are sent. With the largest text only the first two |
| Sections | By aisle: Produce, Dairy, Bakery, Meat & fish, Pantry staples, Other |
| Row | ≥ 60 pt; tick circle (28 pt) on the leading edge; name (Headline), quantity (Meta); the whole row ticks. Swipe or long press: Amount, Remove (Undo); long press: Prices, for a product we know |
| Tick | Haptic, strike-through, moves to **In the cart**; adds to the pantry with an estimated expiry ([#14](https://github.com/traista-eugen/merinde/issues/14)); first time only, toast "Ticked items go to the pantry · Undo" |
| Who ticked ([#29](https://github.com/traista-eugen/merinde/issues/29)) | Ticked rows show the member's initials and name ("Ioana", "You"); others' ticks appear live. The latest tick is first. Someone who left the household shows no name |
| Untick | Back to its aisle; removed from the pantry, except what was used already ([rules](../architecture.md#ticked-food-in-the-pantry)) |
| Live | Changes from others animate in; a new row is tinted Herb and shows "Ioana added" for 5 seconds |
| Done shopping | Prominent button pinned above the tab bar once something is ticked → clears the ticked items, then the Done shopping sheet. Needs internet |
| Empty | "The list is empty", "Plan the next days to fill it, or add items above." |

## Compare shops (sheet, medium)

- All totals use unit prices (per kg, litre or piece), so pack sizes compare fairly ([#40](https://github.com/traista-eugen/merinde/issues/40)).
- **Split card** (Herb-tinted, only when it saves ≥ 5 RON, or 1 EUR, and ≥ 5%): "Split and save 6,10 RON", total "About 78,10 RON instead of 84,20 RON at Lidl alone" (the split and what it saves, both from the backend, so it can be less than Lidl's own total, which counts the soap too), then one line per shop with its items and subtotal, and "Without soap: no price at Lidl" for what is left out ([#35](https://github.com/traista-eugen/merinde/issues/35)).
- **One shop:** a row per shop with estimated total and "5 of 6 priced"; the cheapest gets a Herb "Cheapest" pill.
- Footnote: "From receipts scanned by Merinde households in the last 60 days. The sums use prices with a loyalty card where people had one. What a shop has no price for counts as at the other shops."
- When the list changes under the sheet and there aren't enough prices any more, it says so.

## Done shopping (sheet, medium)

- Herb check, "6 items went to the pantry", their names as chips, "Their expiry dates are estimates. You can change them in the pantry." Things that aren't food aren't counted.
- "Scan the receipt to record what you paid." ([#16](https://github.com/traista-eugen/merinde/issues/16))
- Scan receipt (`.borderedProminent`) → receipt scanner; Not now. Ticked items are cleared from the list either way.
