# Portions and cook-once meals

_2026-12-27, sections 5 and 6 added 2026-12-29. In the MVP: cook once ([#57](https://github.com/traista-eugen/merinde/issues/57)), adapting ([#58](https://github.com/traista-eugen/merinde/issues/58)), portion size by hand ([#60](https://github.com/traista-eugen/merinde/issues/60)), calorie goal ([#132](https://github.com/traista-eugen/merinde/issues/132)) and separate food ([#133](https://github.com/traista-eugen/merinde/issues/133)). The rest comes after it. Built so far: separate food, by hand and with the AI ([section 6](#6-separate-food-for-some-of-you)), portions by hand ([section 3](#set-by-hand)) and the calorie goal ([section 5](#5-your-calorie-goal))._

Five features around one question, **how much to cook this time, and for whom**:

1. **Cook once, eat 2–3 days:** a pot of ciorbă, a stew, a tray of lasagne.
2. **Adapt one cooking to what you bought:** shops don't sell exactly 1 kg of chicken. The saved recipe stays as it is.
3. **Portion sizes per person:** set by hand, or suggested from sex, age and weight.
4. **Your own calorie goal:** how much of the shared dish is yours.
5. **Separate food:** another dish for some of you at the same meal.

## Build order

| Step | What | Needs |
|------|------|-------|
| 1 ([#57](https://github.com/traista-eugen/merinde/issues/57)) | Cook once, eat 2–3 days. Everyone counts as 1 portion | [#11](https://github.com/traista-eugen/merinde/issues/11), [#10](https://github.com/traista-eugen/merinde/issues/10), [#30](https://github.com/traista-eugen/merinde/issues/30) |
| 2 ([#58](https://github.com/traista-eugen/merinde/issues/58)) | Adapt one cooking to the amount you bought | Step 1, [#13](https://github.com/traista-eugen/merinde/issues/13), [#14](https://github.com/traista-eugen/merinde/issues/14), ingredients matched to products |
| 3 ([#59](https://github.com/traista-eugen/merinde/issues/59), [#60](https://github.com/traista-eugen/merinde/issues/60)) | People without an account (children), and a portion size set by hand per person | [#28](https://github.com/traista-eugen/merinde/issues/28) |
| 4 ([#62](https://github.com/traista-eugen/merinde/issues/62)) | Suggested portion from sex, age, weight and activity | Step 3, decision record ([#67](https://github.com/traista-eugen/merinde/issues/67)), consent, privacy notice and deletion ([#61](https://github.com/traista-eugen/merinde/issues/61)) |
| 5 ([#132](https://github.com/traista-eugen/merinde/issues/132)) | Calorie goal, your part of a dish | [#37](https://github.com/traista-eugen/merinde/issues/37) (calories per serving), [#60](https://github.com/traista-eugen/merinde/issues/60), and for the goal its own consent, notice and deletion, as in [#61](https://github.com/traista-eugen/merinde/issues/61). Not step 4. Decision [0013](decisions/0013-calorie-goal.md) |
| 6 ([#133](https://github.com/traista-eugen/merinde/issues/133)) | Separate food at the same meal | [#128](https://github.com/traista-eugen/merinde/issues/128), [#111](https://github.com/traista-eugen/merinde/issues/111): both change the same table |

Each step is useful once the ones it needs are in; they aren't built in this order. After [#111](https://github.com/traista-eugen/merinde/issues/111): separate food (6), then calories per serving ([#37](https://github.com/traista-eugen/merinde/issues/37)), portions by hand ([#60](https://github.com/traista-eugen/merinde/issues/60), members only until [#59](https://github.com/traista-eugen/merinde/issues/59)) and the calorie goal (5). Steps 1 to 3 and 6 store no body data.

## 1. Cook once, eat 2–3 days

### Rules

- **A pot covers the day it's cooked and up to 2 more days.** The last meal is at most the same meal two days later (cooked Monday dinner → Wednesday dinner), which stays inside the UK Food Standards Agency's 48 hours for leftovers ([source][fsa-cook]).
- **Every recipe says how long it keeps:** `keeps_days` in the recipe content, 1 (eat the same day) to 3. The AI sets it; code caps it.

| Dish | `keeps_days` |
|------|--------------|
| Ciorbă, soups, stews, beans, curry, roasts, lasagne | up to 3 |
| Anything with cooked rice (pilaf, sarmale, ciorbă de perișoare) | 2, capped in code by keyword; the FSA says 24 hours for rice ([source][fsa-rice]) |
| Salads, fried food, omelettes, fish (our own cautious choice) | 1 |

- **Counted meal to meal:** the last meal is at most the same meal `keeps_days` − 1 days after cooking. So rice cooked Monday lunch can be planned until Tuesday lunch, not Tuesday dinner.
- **Recipes without `keeps_days`** (saved earlier) count as 1 until the cook says otherwise.
- **The app shows on a pot:** "Into the fridge within 1–2 hours. Reheat only what you'll eat, once, until steaming hot."

### What the user sees

| Where | Change |
|-------|--------|
| Plan setup | Toggle "Cook once, eat 2–3 days" (remembered) |
| Plan, cooking day | "Ciorbă de legume · cook for 3 days · 9 servings" |
| Plan, next days | Same cover tile, "From Monday's pot · day 2 of 3"; no ingredients to buy |
| Meal row | "Eat again on…" picks the next days by hand; "Plan this meal again" takes one day out of the pot |
| New recipe, Add to plan | "For 1 / 2 / 3 days", which sets the servings |
| Cooked it | Subtracts the whole pot once, on the cooking day |

### Data

- **New table `cooking`:** one time you cook a recipe, for one meal or several. `id`, `household_id`, `recipe_variant_id`, `cook_on`, `cook_meal`, `servings` (everything cooked, 1–20), `cooked_at`. `cooked_at` and `recipe_variant_id` move here from `meal_plan_entry`; `plan_meals`, "Cooked it" and its Undo change with them ([#98](https://github.com/traista-eugen/merinde/pull/98)). Same access rules and composite foreign keys as the other household tables. Section 2 adds the adapted amounts here. [Cooking times](cooking-times.md#2-ready-by) add when it should be ready, who cooks and adapted step times.
- **`meal_plan_entry`:** add `cooking_id`; meals from the same pot share it, and what moved to `cooking` is gone here, so the two can't disagree. `servings` changes from `smallint` to `numeric(4,2)`, because step 3 brings quarter portions.
- **`recipe_version.content`:** add `keeps_days`. It's JSON, so no migration.

### Changes to `meal-plan`

Today the prompt says "Don't plan the same dish twice" and every meal must carry its own recipe, so a pot can't be expressed.

- **Input:** `batchCooking: boolean`, plus the portions per meal.
- **Output:** a third kind of meal, `{ meal, uses_pantry, same_as: { date, meal } }`, pointing to an earlier meal in the plan. The "same dish twice" rule then applies only to separately cooked dishes.
- **Servings:** the prompt gives the exact pot size for each number of meals (for 3 people 3, 6 or 9 servings for 1, 2 or 3 meals; with portion sizes from step 3, 3.25 portions per meal give 4, 7 or 10), so quantities and the missing list cover the whole pot.
- **Checked in code, not only in the prompt:** `same_as` points to a meal that is really cooked earlier, within `keeps_days`, counted meal to meal, and the 2-day limit; servings match the table. Otherwise `invalid_output`, as today.
- **Allergies:** a pot is checked against everyone who eats from it on any day.

### Edge cases

| Case | Behaviour |
|------|-----------|
| A day is removed before cooking | The pot shrinks and the missing list is recalculated |
| The cooking day is removed | Cooking moves to the next meal from that pot |
| A day is removed after cooking | The pot stays; "Portions left: 3" offers another meal inside the limit |
| Pot over 20 servings | Fewer days; 20 is the current recipe limit |
| Plan shorter than the pot | The pot covers only the planned days |

Later: freezing portions, and leftovers as pantry items ([brainstorm](brainstorm.md)).

## 2. Adapt one cooking to what you bought

The recipe says 1 kg of chicken, the pack has 1.3 kg. The cook adapts **this cooking only**; the recipe, its versions and other planned meals don't change.

### Choices

Example: ciorbă de pui, 10 servings, with 1 kg chicken, 400 g carrots and 800 g potatoes.

| Bought | Choice | Result | Done by |
|--------|--------|--------|---------|
| 1.3 kg | **Make more** | Everything × 1.3: 13 servings, 525 g carrots, 1,050 g potatoes. Says "3 more servings than you need" and lists what else to buy | Code |
| 1.3 kg | **Same servings, use it all** | 10 servings with 1.3 kg chicken; the rest unchanged | Code |
| 1.3 kg | **Keep as planned** | 1 kg in the pot, 300 g stays in the pantry | Code |
| 700 g | **Make less** | Everything × 0.7: 7 servings, enough for 2 dinners instead of 3 | Code |
| 700 g | **Same servings, with less** | 10 servings with 700 g chicken; the rest unchanged | Code |
| 700 g | **Buy the rest** | 300 g goes back on the list | Code |

- **"Rebalance the recipe"** (optional, after "Same servings"): the AI adjusts the other amounts, liquid and cooking time around the amount you have.
- **Preselected:** up to 10% off, the real amount is used without asking. Up to 25% off, "Same servings". Beyond that, "Make more" or "Make less".
- **Several amounts differ:** each keeps its real amount for "Same servings". For "Make more" or "Make less", the cook picks which ingredient sets the size.
- **Countable things** (eggs, onions) round to whole pieces, as in [#30](https://github.com/traista-eugen/merinde/issues/30).

### Where the real amount comes from

| Moment | How |
|--------|-----|
| In the store | List row → "Got a different amount" → 1.3 kg. A plain tick still means "as listed" |
| Receipt scan | The line's quantity corrects the ticked item, without counting it twice ([#14](https://github.com/traista-eugen/merinde/issues/14)) |
| Before cooking | Open the recipe from the plan and tap any amount |
| Cooked it | Edit the amounts really used before subtracting |

When a bought amount differs by more than 10%, the planned meal shows a card: "You bought 1.3 kg chicken, this uses 1 kg", with the choices. If two planned meals use the same product, the app asks which one to adapt.

### On the recipe

- Opened **from the plan**, it shows the adapted amounts, marked "Adapted for Monday" with the original next to each change, and "Back to the recipe's amounts".
- Opened **from Recipes**, it shows the saved recipe, unchanged.
- **"Save as a variant"** keeps an adaptation that turned out well.

### Data

- **`cooking`:** add `content` (the adapted recipe, same shape as `recipe_version.content`; null = the saved recipe scaled to `servings`), `recipe_version_id` (the version it was adapted from) and `change_note`.
- **Later edits to the recipe** don't touch an adapted cooking. The app says "The recipe changed since" and offers to start again from the new version.
- **`shopping_list_item`:** add `bought_quantity` and `bought_unit` (null = as listed). The pantry gets the bought amount.
- **Missing list and Cooked it** read the cooking's amounts, not the recipe's.

### Rebalancing with AI

- Uses the existing `recipe-edit` task with a request the app writes ("Use exactly 1.3 kg chicken, keep 10 servings"). The result goes to `cooking.content`, not to a new recipe version.
- **Checked in code:** the fixed amounts and the servings come back exactly as asked, otherwise `invalid_output`. Allergies are checked again, as for any edit.

### Limits

- "Make more" stops at 20 servings and doesn't stretch a pot past its 2–3 days: extra servings mean bigger portions or another meal inside the limit.
- An ingredient not matched to a product can't trigger the card. The cook can still change its amount by hand.
- After "Cooked it", the cooking is history and can't be adapted.

## 3. People and portion sizes

**Problem:** `member.user_id` must be a real account, so a child without a phone can't be added, and their allergies aren't checked.

- **New table `dependent`:** `id`, `household_id`, `display_name`, `diets`, `allergies`, `managed_by` (the adult who edits it). Visible to the household, like members.
- **Everywhere that asks "who's eating"** takes members and dependents. When `eaters` is left out it must mean **both**, or a child's allergy would be skipped.
- **`portion`** on `member` and `dependent`: `numeric(3,2)`, 0.5–2.0 in steps of 0.25, null = not set. Shown as Small ¾, Normal 1, Large 1½, or a stepper.

**Which portion counts:** changed for this meal → else from the calorie goal ([section 5](#5-your-calorie-goal)) → else set by hand → else suggested (step 4) → else 1.

**Pot size** = sum of portions × meals, rounded up to a whole serving. One meal per pot until cook once ([#57](https://github.com/traista-eugen/merinde/issues/57)).

### Set by hand

Members only until [#59](https://github.com/traista-eugen/merinde/issues/59). Built ([#60](https://github.com/traista-eugen/merinde/issues/60)). Screens: [member page](design/navigation.md#household-sheet), [who takes how much](design/recipes.md#who-takes-how-much).

- **Anyone in the household sets anyone's portion:** whoever cooks knows who wants seconds. Diets and allergies stay each person's own. It is a serving size, not body data.
- **It counts when a dish is planned** or a recipe written: servings start at the portions of who eats it. A portion changed later changes what is planned too, until the dish is cooked, as in [section 5](#rules-1): plans, those of the AI too, store servings only when someone chose them. So does the app: it sends a number only when someone picked one, also with Undo and when a dish gets other people.
- **Splitting a dish:** each person takes their portion, and the rest is left over. When fewer servings are cooked than the portions add up to, everyone gets less in the same proportion.
- **Grams are approximate, and nobody weighs anything:** what the ingredients of one serving weigh, raw as in the list, × the part, to the nearest 50 (10 under 100 g). On the recipe's card "about 350 g of raw ingredients"; the sheet with everyone's parts says it in a line below.
  - The app works it out itself, also offline, with the [weights of common foods](architecture.md#ingredient-matching). Water that boils off or soaks in isn't known, so rice and pasta weigh more on the plate.
  - Oil and lard count up to 27 g per serving, [as for calories](nutrition.md#simple-rules).
  - Seasonings (herbs, spices, salt) and oil may be without an amount, and a few leaves or a clove don't matter. The whole name has to be a seasoning: "macrou cu piper" isn't one, nor are "peppers". "Ardei iute" is, like a chilli.
  - **No grams, only portions,** when something that may be heavy can't be weighed:
    - a piece ("1 chicken"), or no amount at all ("Chicken thighs");
    - a cup of a food whose weight per ml the app doesn't know ("6 cups baby spinach"). Of a spoon it takes 1 g per ml, up to one tablespoon per serving. The same for ml, which are for liquids;
    - a bunch of anything but herbs;
    - water or stock that may be poured away. Together they count up to 100 ml per serving. Unless a step drains something, also up to 150 ml with stock, up to 750 ml in a soup or stew (by the title), and up to four times the rice, flour or lentils that take them up. "Water for boiling" and "stock for poaching" never count.
  - Under 10 g nothing shows.
- **Servings really cooked** are kept on the planned dish. Undo of a removal brings them back.

## 4. Suggested portion

### Formula

1. **Energy at rest** (kcal/day), Henry 2005 "Oxford" equations from weight `W` in kg ([paper][henry], Table 12). EFSA uses the same equations for its energy values ([draft opinion][efsa]).

| Age | Male | Female |
|-----|------|--------|
| 3–9 | 23.3 W + 514 | 20.1 W + 507 |
| 10–17 | 18.4 W + 581 | 11.1 W + 761 |
| 18–29 | 16.0 W + 545 | 13.1 W + 558 |
| 30–59 | 14.2 W + 593 | 9.74 W + 694 |
| 60+ | 13.5 W + 514 | 10.1 W + 569 |

2. **× activity:** low 1.4, moderate 1.6 (default), active 1.8, very active 2.0 (EFSA's four levels).
3. **÷ 2,000 kcal** (the reference adult on EU food labels) = portion, rounded to 0.25, kept between 0.5 and 2.0.

- **Sex not given:** the average of the two equations.
- **Why steps of 0.25:** the paper's standard error for men of 30–59 is 0.693 MJ, about 265 kcal a day at moderate activity, or 0.13 of a portion. Finer steps would only look precise.
- **Height isn't asked:** the weight-only equations are enough for this precision.

### Example

Invented people, moderate activity, ciorbă for dinner on 3 days:

| Who | kcal/day | Portion | From 1.5 l per dinner |
|-----|----------|---------|------------------------|
| Man, 40, 85 kg | 2,880 | 1.5 | ~700 ml |
| Woman, 38, 62 kg | 2,077 | 1 | ~450 ml |
| Boy, 7, 24 kg | 1,717 | 0.75 | ~350 ml |
| **Together** | | **3.25** | |

Pot: 3.25 × 3 = 9.75 → **10 servings**.

**Splitting the dish:** in portions, with about how many grams that is [from the ingredients](#set-by-hand).

### Limits

- **No suggestion under 3 years.** The portion is set by hand.
- **Pregnancy, breastfeeding and medical diets:** the app doesn't ask. It says the suggestion doesn't cover them and to follow a doctor's advice.
- **Very high weight:** the estimate runs high; the 2.0 cap and the manual size cover it.
- **Birthdays:** the equations jump between age bands (a 65 kg boy goes from 1.5 to 1.25 at 18). The manual size wins if that looks wrong.
- **Not a diet tool:** this suggestion is a serving size, not a target. No weight history, no praise or warnings. This keeps the non-goal in [vision.md](vision.md).

### Where it runs

- In **Postgres**, as a function the backend calls for a list of people. It returns only `person → portion`.
- **Nothing about the body goes to any AI provider.** AI prompts get only a number of servings, and from section 5 how light or hearty a dish should be.

## 5. Your calorie goal

Decision: [0013](decisions/0013-calorie-goal.md). Everyone eats the same dish; the app says how much of it is yours. Built ([#132](https://github.com/traista-eugen/merinde/issues/132)). Screens: [your part of a dish](design/pantry-plan-list.md#your-part-of-a-dish).

### Rules

- **You type the goal:** 1,200 to 4,500 kcal a day. You say yourself that you're 18 or over; the app stores no age. The app doesn't propose one. For children and people without an account there is none.
- **The day is split over the meals:** breakfast 25%, lunch 35%, dinner 30%, the other 10% for snacks, planned or not. You can change the split; it always adds up to 100%.
- **Your part** = goal × the meal's share ÷ calories per serving, rounded to 0.25 and kept between 0.5 and 2 servings.
- **When it doesn't fit** (a very rich or very light dish), it stays at 0.5 or 2 and says how many calories that is.
- **You can take more or less** at one meal. The goal and the other meals don't move by themselves; the day's total does.
- **A recipe without calories:** your portion set by hand counts, else 1.
- **A recipe whose calories are [incomplete](nutrition.md#a-number-that-isnt-complete)** has more than the number says, so the part would be too big. Never show it without saying what isn't counted.
- **What to cook:** everyone's portions together, rounded up to a whole serving, as in section 3. Until the dish is cooked, a changed goal or part changes the servings and the missing list too, unless someone set the servings by hand (`servings` is null when worked out, a number only when someone chose it). What is already on the shopping list stays.
- **A cooked dish stays as it was:** parts and servings to cook are kept when it is marked cooked, and worked out again if it wasn't cooked after all. You can still take more or less of it at the table; the servings cooked don't move.
- **Always "about":** quantities, oil left in the pan and estimated foods make it imprecise. Rounded to 10 kcal.

### Example

Invented people. Roast chicken with salad, about 480 kcal per serving, at dinner (30%):

| Who | Goal | For dinner | Part | That is |
|-----|------|------------|------|---------|
| Ana | 2,000 | 600 | 1¼ | ~600 kcal |
| Mihai | none | – | 1 | ~480 kcal |
| Ioana | 1,600 | 480 | 1 | ~480 kcal |
| **Together** | | | **3¼** | 4 servings to cook, ¾ left |

**In grams:** 1,600 g of ingredients for 4 servings are about 400 g each, so Ana takes about 500 g. Nobody weighs the cooked dish.

### What the AI gets

- **One word per dish:** light (under 450 kcal per serving), medium (450–650) or hearty (over 650), from the average of what the people with a goal have for that meal. No number, no goal, nor who has one.
- **Only when at least two people eat the dish.** With one, the prompt would put the word next to their name. They can still ask for "something light".
- **A new recipe** isn't for a certain meal. It gets the word only when the request names one meal ("cină rapidă", "quick lunch"), with that meal's share. Changing a recipe, or a variant of one, gets none, except a dish made for some of you in an AI plan.
- **The words aren't explained in calories** in the prompt, and it says not to repeat them. Servings in a prompt are by the portions set by hand.
- **Why not a number:** with a single goal in the household, the number divided by the meal's share is the goal.
- **Checked in code:** calories are worked out from the ingredients ([#37](https://github.com/traista-eugen/merinde/issues/37)), not taken from the AI's word. Outside the band: the recipe stays, and the parts are worked out from the real number.
- **Allergies and diets come first,** then the request, then calories.

### Who sees what

| Who | Sees |
|-----|------|
| You | Goal, split, calories of your part, your day |
| The household | Your part of each dish (1¼), to fill the plates. Over several meals the goal can be worked out fairly closely from it; the consent line says so |
| AI providers | Light, medium or hearty, per dish. Never the goal |
| Logs, analytics | Nothing of this |

### Data

- **`calorie_goal`:** `user_id`, `kcal`, the share of each meal, `consented_at`, `consent_version`. Only that person reads it. No history. Turning it off or deleting the account deletes the row. Encrypted backups usually keep it for about 3 months more, and the consent page and the delete question say so without promising a limit: copies on a Mac go after 90 days only when `fetch-backup.sh` runs, the newest one always stays, and a server that makes no new backups keeps its last ones. It belongs to the person, so it stays when they leave the household, and their parts show in the next one they join: the app says so before joining. On the phone it is only in memory: never stored, in a notification or in a log, and gone on signing out.
- **`meal_portion`:** one row per person and meal, with the recipe, only when they changed their part. The household reads it; each person writes only their own, of a dish they eat. It names the recipe and not the planned dish, which gets a new id whenever its servings or people change, or with Undo. While they eat something else it doesn't count. It goes when they leave the household.
- **`to_cook`, `cooked_parts`** on a cooked dish: what was worked out when it was cooked. Turning the goal off puts your portion set by hand in `cooked_parts` instead (`to_cook` is what was cooked, so it stays), and leaving the household takes you out.
- **`cooked_servings`** on the planned dish, from [section 3](#set-by-hand) (on `cooking` once section 1 is in). `cooked_amount` and `cooked_unit` are there too, but the app doesn't use them: nobody weighs the cooked dish.
- **A function in Postgres** (`private.worked_out_parts`) returns `person → part`, only for a dish in the caller's plan, and no calories for others. A second one (`private.dish_size`) returns the word for the AI. Nothing else reads a goal, not even the server's own role. Someone who really wants to can still work out a goal by planning dishes and watching the parts; this is a household, and the consent line says it.

### Limits

- **Not a food diary:** the day adds up what is planned, not what was eaten elsewhere.
- **Below 1,200 kcal nothing is saved:** "For less than 1,200 kcal, follow a doctor's plan." 1,200 is our own cautious limit, not a published one: check it with a doctor or dietitian before households outside the family use it.
- **The page says** it isn't for pregnancy, breastfeeding or an eating disorder, and to ask a doctor.
- **Tone:** no red numbers, no "over", no streaks. "About 1,480 of 1,900 kcal planned", nothing more.

## 6. Separate food for some of you

One meal, up to 3 dishes: **the shared one, and others for people you name.** Everyone has exactly one of them, or isn't eating.

### Rules

- **The shared dish is for everyone else,** including whoever joins the household later.
- **For someone's own dish** you choose: the same dish, changed for them (a variant); a saved recipe; or a new one.
- **"Same dish, changed" comes first:** most of the work and the ingredients stay the same.
- **Who eats the shared dish:** the members, minus who is left out, minus who has an own dish at that meal. Worked out in one place, used by the allergy check, servings and screens.
- **Someone always eats the shared dish.** When nobody would, an own dish takes its place (the first of the request or meal that isn't cooked, else the first), so whoever joins later still has a dish that is checked. A cooked shared dish stays, even for nobody. "Nobody left, so everyone counts" ([#128](https://github.com/traista-eugen/merinde/issues/128)) only happens once nobody has an own dish: until then the meal is still for someone, so left out by name stays that. Once it has happened it stays so.
- **Removing the shared dish** asks: the whole meal, or only this dish. Only this dish: its people are left out by name, and an own dish takes its place.
- **The AI plans a meal whole or not at all.** If one dish breaks an allergy, or someone changed the meal meanwhile, none of its dishes is saved. So nobody lands on a shared dish that was checked without them. Picking a recipe by hand still asks "Plan it anyway?".
- **A cooked dish keeps its people and is never replaced;** only the meal's other dishes can be. Nobody moves to it or off it: when the shared dish is cooked, whoever loses their own dish is left out of the shared one by name. Whoever joins after it was cooked isn't on it, as with any cooked meal. Whoever was left out stays so as long as anyone who ate it is still in the household.
- **Diets and allergies count per dish,** only for the people who eat it.
- **Food on the same table:** when a dish contains something that anyone at that meal is allergic to, though they eat another, the meal says "Keep them apart: the dish for Ioana has nuts, and Mihai is allergic." It covers every dish, the shared one too. Code decides it, from the same check; where the check can't be sure, it says "Check: may contain…".
- **Removing someone's own dish** puts them back on the shared one, with the usual warning if it doesn't suit them, also when their own was cooked already. A shared dish whose recipe was deleted can't be checked, so that asks too.
- **In the setup:** "Eats separately", per person, with the meals and an optional wish ("no meat"). Remembered on this phone, like the rest of the setup.
- **At most 2 own dishes at a meal:** each person who eats separately gets one, or "the same as Ioana". With 2 taken, a third person can only join one of them.

### In the app

- **`MealTable`** works out who eats what for every screen, warning and change. When in doubt, someone eats the shared dish. It shows as many dishes as the server sends, though it adds at most 2 own ones.
- **A change sends the whole meal** with the dishes that were on screen at the tap. If others are there by then, theirs stay and the app says so. Undo works the same way.
- **Written for one person:** the recipe is checked for them alone. The plan then checks every dish for who eats it, and "Keep them apart" covers the others at the table.

"Eats separately" in the setup (`EatsSeparately`):

- **Who is in no group has the shared dish.** So does someone with no meal picked, and whoever had "the same as Ioana" once Ioana is switched off or leaves.
- **Remembered for one household,** gone on sign-out. Who leaves is taken out, and is on the shared dish if they come back.
- **Someone who isn't eating** has no dish, whatever the setup says. If Ioana isn't, who has the same as her still gets that dish.
- **"Plan again", "Plan another", "Plan now" and "Try again" for a missing dish** keep who eats what at that meal. The wish is always the one the setup has now, and only when it is for exactly the same people. Else a wish could reach someone it wasn't written for, or one that was taken back would come again.
- **"Try again" after a lost answer** repeats exactly the same request with the same id, old wish included, so nothing is planned or paid for twice.
- **When a dish with a wish breaks an allergy,** the card says the wish that was sent and opens the page to change it.
- **Someone alone in the household** has no own dish: the setup doesn't show it, so none is sent.
- **Many dishes** need nothing from the person: the app asks in [parts](architecture.md#a-long-plan-comes-in-parts), and own dishes count.

### What the AI gets

- The groups per meal: who eats together, their diets and allergies, and the wish. It returns one dish per group and shares ingredients and work where it can.
- **Never a pot, pan, tray, board or oil** shared between a dish and one that someone eating it is allergic to. The prompt says so; code can't check it, so "Keep apart" shows whenever such dishes meet.
- **Output:** a new kind of dish, "the shared one, changed", with its own full recipe and variant name. It's saved as a variant of the shared dish's recipe, and `plan_meals` takes it as such. It says what became of each ingredient of the shared dish (`from_ref`, `removed`), and code carries the allergens over, as `recipe-variant` does; else a tag the AI forgets would hide an allergy. When the shared dish is a saved recipe, the plan's prompt has only its title and ingredient names, so the change is a second request, to `recipe-variant`. "Don't plan the same dish twice" doesn't count it. `same_as` ([section 1](#changes-to-meal-plan)) also names the dish.
- **At most 28 dishes in one request,** the most a plan can have today, so plans without own dishes don't change. More than that: fewer days (whole ones, the first), and the answer says which meals are left (`too_many`). More than fits: 14 dishes, without own ones, take 60–100 of the 120 seconds, so the app asks for about 8 at a time ([#147](https://github.com/traista-eugen/merinde/issues/147)) and never gets there.

As built in the server (`server/internal/ai/tasks/separate.go`):

- **Its own prompt and schema,** only when someone eats separately; other plans are asked for as before. Diets, allergies, servings and saved recipes ("not for g2") count per group.
- **The second request** has the recipe, the group's diets, allergies, servings and wish, what the others at the table can't have, the meals that are planned already with their ingredients, and the pantry minus what the plan's other dishes use. Food that a dish still to be written lists stays in it when nobody can work out how much the others use. A meal that won't be saved uses nothing. At most 4 run at once. Two that run at once don't know of each other, so both may count on the same food; what's missing is worked out from the saved plan anyway.
- **Both requests share the 120 seconds.** With less than 15 left, the second isn't sent. It isn't sent either when the meal can't be saved anyway.
- **A dish that is missing** from the answer costs only its meal (`failed`), also when that is a meal at which everyone eats the same. So does a saved recipe that isn't for them at such a meal. A plan without own dishes asks once more first ([ai-models.md](ai-models.md#task--model)).
- **If the second fails,** takes too long or breaks an allergy, only that meal stays unplanned (`failed` or `allergy`), with none of its recipes saved. The answer is kept like any other, so the same request again costs nothing.
- **Checked against who eats it in the end:** the meal is saved, the plan says who eats each dish, and each is checked with the allergies of that moment. One that doesn't suit undoes the meal. So whoever joins, leaves or adds an allergy meanwhile counts.
- **When nobody can be sure** that an allergen is gone (`unsure_allergens`), a meal with own dishes isn't planned either. That may refuse a good meal, but it is exactly the dish meant to be safe for them. A meal at which everyone eats the same is planned, with the warning, as in any plan.
- **Dishes of a meal agree on their tags:** an ingredient the AI tags only in the changed dish gets the tag in the new shared dish too, and in the other change of it, unless its name says it is without ("lapte de cocos") and the other's name explains the tag ("smântână"). When the name doesn't, as with a tag from a label, both get it. A saved recipe isn't changed that way.
- **When everyone eats separately,** the first own dish is asked for as the shared one, with its wish. When whoever had the shared dish leaves while the AI works, its new recipe isn't kept, unless the other dish is a change of it.
- **What people typed is data** in both prompts: wishes, titles, names.

### Data

_Built in the server and the app ([#133](https://github.com/traista-eugen/merinde/issues/133)). Addresses: [api.md](api.md#meal-plan)._

- **`meal_plan_entry`:** `dish` (0 the shared one, 1 and 2 someone's own). The unique key is household, day, meal and `dish`.
- **Own dishes name their people** in `for_people`, null on the shared one. The shared one keeps who is left out by name ([#128](https://github.com/traista-eugen/merinde/issues/128)). Who has an own dish isn't stored again as left out, so the two can't disagree. `named_at` is when they were named: whoever joined since, or left and came back, is on the shared dish.
- **`private.dish_people`** is the one place that works out who eats a dish; `private.settle_meal` puts a meal right after any change to its dishes, also when someone leaves.
- **`plan_meals`** gets all dishes of a meal together, checks that nobody is on two, and changes the meal only if it's the one the caller saw: `replaces` lists the ids of all its dishes, and if they differ from what is there, the meal stays (`changed`). A single id only matches a meal with one dish. A dish that didn't change keeps its row, with its portions, weight and servings. Everything that looks a meal up by day and meal must also look at `dish`.
- **A cooked dish** is only kept when the request names it by its `id`, with the same people. Anything else leaves the whole meal as it is (`cooked`).
- **An own dish whose people all left the household** is removed, unless it's cooked. Marked as not cooked after all, it goes then; a shared one that nobody eats gives its place to an own dish. When someone leaves while a dish is planned for them, the two wait for each other.
- **One ready-by time per meal:** setting it changes all its dishes, and a new own dish copies it. Each cook gets one reminder per meal, at the earliest start of the dishes they cook that aren't cooked yet. If that start had passed already when the dish was planned, so nobody was told, the reminder is for the next start.
- **Per dish:** servings, missing ingredients, "Cooked it", time to start ([#111](https://github.com/traista-eugen/merinde/issues/111)), pot ([section 1](#1-cook-once-eat-23-days)).

## Privacy

The rules for consent, notice, withdrawal and backups count for the [calorie goal](#5-your-calorie-goal) too; the rest is about body data.

Treat weight, together with age, sex and activity, as **health data** (GDPR Art. 9). It may not always qualify, but this is the safe reading. Have the notice and consent text reviewed by a lawyer before opening to other households.

**New table `body_profile`**, separate from `member` because every member can read all of `member`:

| Field | Notes |
|-------|-------|
| `user_id` or `dependent_id` | Exactly one |
| `sex` | `female`, `male` or null |
| `born` | Month and year only |
| `weight_kg` | Latest value only, no history |
| `activity` | Four levels |
| `consented_at`, `consent_version` | Proof of consent |

| Who | Sees |
|-----|------|
| The person, or the `managed_by` adult for a dependent | Everything; can edit and delete |
| Others in the household, including the owner | Only the portion (1, 1.25…) |
| The rest of the backend, AI providers, logs, analytics | Never the profile |

- **What a portion reveals:** little. For a man of 30–59 at moderate activity, one step covers about 22 kg. The consent screen still says the household sees the portion.
- **Consent:** its own screen, only when someone turns suggestions on; never part of sign-up. Everything works without it.
- **Children:** the age of digital consent in Romania is 16 ([source][ro-age]), so under 16 only a dependent can have a profile, filled in by the `managed_by` adult. A member under 16 with their own account gets no suggestion; their portion is set by hand.
- **Withdrawal:** "Delete my body data" removes the row at once and the portion goes back to 1 or the manual size. Older backups still hold it until they are deleted, after a fixed number of days that the privacy notice names. After a restore, deletions made since that backup are applied again.
- **Leaving the household or deleting the account** deletes the profile. If the managing adult leaves, the child's profile is deleted and the household owner takes over the dependent.
- **Demo household:** invented people only.
- **Apple Health:** not used.
- **App Review** ([guidelines][apple]): 1.4.1 asks health measurements to disclose their method and to point to a doctor; 5.1.3 forbids using health data for advertising. "How is this calculated?" links to the formula.

## Tests

- **Database:** another member, the owner and an outsider can't read or infer a `body_profile` through tables, views or errors; deletion works; a pot can't cross households.
- **Formula:** the example above, each age boundary, sex not given, caps, under 3.
- **`meal-plan`:** pot within limits, rice cap, `same_as` pointing nowhere or too late, servings mismatch, a child's allergy with `eaters` left out.
- **Stock:** cooking a 3-day pot subtracts once, with the adapted amounts.
- **Calorie goal:** the example above; limits 0.5 and 2; nobody else can read or infer it through tables, views or errors, other than from the part; the prompt has no goal or number, and no word when one person eats the dish; deletion.
- **Separate food:** nobody on two dishes; someone who joins is on the shared one, also after it was removed or nobody was left on it; one dish that can't be saved leaves the whole meal unplanned; a changed dish keeps the allergens the AI left out; removing an own dish or planning again when the shared dish is cooked; a dish someone else just added isn't overwritten; each dish checked against its own people; the "keep apart" line; removing a dish; the setup: nobody in two groups, someone who isn't eating or left the household, everyone separately, someone alone, a wish that changed or was taken back before asking again, the 28-dish limit, and requests without own dishes as before.
- **Adapting:** the example above in both directions; the saved recipe and other cookings stay the same; a receipt after a tick doesn't count twice; a rebalance that changes a fixed amount is rejected.

## Open questions

1. **Rice for 2 days, or 3?** The cap follows the FSA, but sarmale and ciorbă de perișoare are often eaten for longer at home.
2. **Two parents per child?** One `managed_by` adult is simpler; the other parent then can't see or update the weight.
3. **Is step 4 worth its privacy cost** once manual sizes exist? Try steps 1 to 3 with the family first.
4. **Are 10% and 25% the right limits** for using a different amount without asking, and for preselecting "Same servings"? They are a first guess.
5. **Is 25 / 35 / 30 / 10 the right first split?** It's our guess, and everyone can change it.

## Design and docs

| Work | Issue |
|------|-------|
| Screens for steps 1 and 2: [plan and list](design/pantry-plan-list.md), [recipes](design/recipes.md), [flows](design/flows.md) | [#63](https://github.com/traista-eugen/merinde/issues/63) |
| Screens for steps 3 and 4: [Household sheet](design/navigation.md#household-sheet), portions, consent | [#64](https://github.com/traista-eugen/merinde/issues/64) |
| Screens for sections 5 and 6: [plan and list](design/pantry-plan-list.md#your-part-of-a-dish) | [#132](https://github.com/traista-eugen/merinde/issues/132), [#133](https://github.com/traista-eugen/merinde/issues/133) |
| [Architecture](architecture.md) and [roadmap](roadmap.md) | [#66](https://github.com/traista-eugen/merinde/issues/66) |
| Decision record for storing body data (hard to reverse once people have entered it) | [#67](https://github.com/traista-eugen/merinde/issues/67) |

[fsa-cook]: https://www.gov.uk/government/publications/cooking-your-food/cooking-your-food
[fsa-rice]: https://www.gov.uk/government/publications/home-food-fact-checker/home-food-fact-checker
[henry]: https://doi.org/10.1079/PHN2005801
[efsa]: https://www.efsa.europa.eu/sites/default/files/consultation/120720.pdf
[ro-age]: https://www.linklaters.com/en/insights/data-protected/data-protected---romania
[apple]: https://developer.apple.com/app-store/review/guidelines/
