# Nutrition

_Rules for [#37](https://github.com/traista-eugen/merinde/issues/37), 2026-12-30. [#60](https://github.com/traista-eugen/merinde/issues/60) (portions) and [#132](https://github.com/traista-eugen/merinde/issues/132) (calorie goal) build on them. API: [api.md](api.md#nutrition)._

Calories, protein, carbs, fat and saturated fat, **shown and nothing more**: no goals, advice, colours or praise ([vision](vision.md)). Nutrition never decides anything about allergies.

## Per serving

- **Worked out in code** (`server/internal/nutrition`) from the ingredients, every time a recipe is read, and never stored. So a change, a variant, a restored or an old version always has its own numbers.
- **Per serving of the recipe as written.** Cooking it for more people changes the amounts, not what one serving has.
- **`~` when anything is estimated,** also when only the weight of "2 pieces" is, and when a number is [incomplete](#a-number-that-isnt-complete).
- **On screen** calories are rounded to 10, grams to 1. What would round to zero but isn't is "<10 kcal" or "<1 g".

### Where a value comes from

| | Source | Stored |
|-|--------|--------|
| 1 | The product the ingredient uses, when its package says it: Open Food Facts or a label photo | `product.nutrition`, shared like the product. Only the backend writes it, from [#17](https://github.com/traista-eugen/merinde/issues/17) on |
| 2 | An AI estimate for the food's name. It also fills what a label leaves out, often saturated fat | `food_estimate`, private to the household |

- **An estimate** has the values per 100 g of what is eaten, how much of the food that is (bones, peel), and what 1 ml, a piece, a clove, a slice and a bunch weigh. All at once, so that one request is enough for nearly every food.
- **A weight nobody knew** can still come: when a recipe measures a known food in a unit that none had before ("1 piece"), the food can be asked about once more for that unit. A later answer only fills what was missing; what is known stays.
- **Bones and peel** are taken off a label's food too, by the estimate. Without an estimate nobody knows, so all of it counts.
- **No weight for "1 piece" of chickpeas,** rice, flour or pasta: nobody counts them one by one, so the ingredient is `no_weight` instead of one grain. Only the prompt says so; in code no limit tells a chickpea from a mint leaf. Recipes give a tin or pack in g or ml, a tin by its drained weight.
  - **Estimates stored before** ([#146](https://github.com/traista-eugen/merinde/issues/146)) keep such a weight, because what is known stays: "2 pc năut" goes on counting 1 g in that household, with nothing marked as missing. A recipe written now asks for grams, or for "năut la conservă", which is another food.
- **The same food** is the same name, whatever its case, accents and punctuation.
- **Why not one list for all households:** the names come from people's own recipes, so they could say who cooks what, and one household's odd name would set the numbers of another. A food costs well under a cent. Estimates don't go into `product.nutrition` either, because products are shared.

### What doesn't count

Nothing is counted as zero without a word. An ingredient that can't be counted is listed with its reason, and the rest is added up without it:

| Reason | Means |
|--------|-------|
| `no_amount` | "To taste". Not for salt, water and other food with at most 5 kcal per 100 g: those are zero in any amount |
| `no_weight` | Nobody knows what "1 piece" of it weighs |
| `no_value` | The AI's answer couldn't be true |
| `not_estimated` | Nobody has asked yet. Until then the recipe has no numbers at all: a total without the chicken would only mislead |

### A number that isn't complete

`incomplete` says that an ingredient that matters isn't counted, so there is more in the dish than the numbers say.

- **What matters:** everything without a weight or value, and of what is "to taste" only food with at least 300 kcal per 100 g, such as oil, butter or sugar. Else nearly every recipe would be incomplete because of its pepper. Our own rule of thumb; the ingredient keeps its reason either way.
- **The strip** then names everything that isn't counted, the pepper too: "~510 kcal", "not counted: oil, parsley and pepper". Never the numbers alone.
- **"Not counted", never "without":** "without walnuts" under a dish that has walnuts could be read by someone with an allergy as a dish that has none.
- **A day** with such a dish says so too: "~1,850 kcal · 86 g protein", "some ingredients aren't counted".
- **What the app can't read** in an answer counts as unknown: no numbers, or not complete, never zero. The recipe and its allergy cards show all the same.
- **No numbers at all** when what could be counted has no calories: salt and water next to a chicken nobody can weigh.
- **A calorie goal** ([#132](https://github.com/traista-eugen/merinde/issues/132)) must not be divided by an incomplete number without saying so next to the result: the part would come out too big.

### Simple rules

- **Raw or cooked:** the weight counts as the ingredient is written, raw or dry unless its name says otherwise ("cooked rice"). Water that boils off or soaks in has no calories, so the cooked weight doesn't matter.
- **Oil for frying:** oil or lard counts up to 2 tablespoons (27 g) per serving when a step fries something, or the oil is "for frying"; the rest stays in the pan, and the ingredient says so. Our own rule of thumb, not a measured value.
  - Only when the food itself is oil: not "tuna in oil". And only when the recipe does the frying: not for "fried onions" or toast.
  - **Limit:** all oil of a recipe that fries is taken together, so the oil of a mayonnaise next to home-made chips is cut too.
- **Everything else counts whole,** also fat that drips off and wine that partly boils away.
- **Measures:** teaspoon 5 ml, tablespoon 15 ml, cup 250 ml, pinch 0.5 g.

### Checked in code

What fails is dropped, never corrected:

- **Per 100 g:** at most 902 kcal, no nutrient below 0, all of them but fibre together at most 102 g, saturated fat not above fat.
- **Calories fit the rest:** 4 kcal per g of protein and carbs, 9 of fat, 7 of alcohol, 2 of fibre, within 25% or 40 kcal.
  - Not above that: kJ read as kcal land there.
  - Below that, carbs may have few calories or none when protein and fat are under 1 g together: sweeteners and baking powder. So sugar with too few calories gets through, but flour doesn't.
  - On a label carbs may always: some count fibre as carbs, as for cocoa.
- **Weights:** 1 ml 0.2–2 g, a piece 0.1–5,000 g, a clove 0.05–50 g, a slice 1–500 g, a bunch 3–1,000 g. A wrong weight goes alone; the values stay.
- **Amounts:** more than a million of a unit is a slip, and `no_weight`.

## Asking the AI

- **When:** only on a tap. Where something can still be asked (`can_ask`), also only what a piece of a known food weighs, there is a button: in the recipe, and one in the plan for all its dishes, at most 30 recipes at a time. **Never** because someone opens a screen, and not by itself after a recipe or plan was saved.
- **What:** one request with all new foods, and known ones without the weight a recipe needs, of up to 30 recipes, at most 40 foods; the most used go first, and the app asks for the rest in further requests: only while the server and the phone both count fewer open foods than before, and only about versions that are still the current ones. When there is nothing new, nobody is asked and nothing is paid.
- **What the AI gets:** the foods' names, the units the recipes measure them in, and the language of the phone that asks, because "prune" is another fruit in Romanian than in English. No recipe, diet, allergy or goal. The usual ways to say who a food is for are cut off when that is a member: "for Ana", "pentru Ana", "lui Mihai", "(Ana)", "Ana's". Others aren't recognised ("pâinea Anei") and go along.
- **What it costs:** about $0.02 for a new recipe of 14 foods with Muse Spark (measured), perhaps a tenth of that with a small model ([ai-models.md](ai-models.md#task--model)). Less and less, as a household cooks with mostly the same foods.
- **When it fails:** nothing is saved, and the button is there. The app doesn't try again by itself; "Try again" sends the same request, so an answer that got lost isn't paid for twice. While a request runs, the same recipe can't be asked about from another screen. The gateway asks one more time when the answer's format is wrong, as for every task. A food the answer skipped stays unasked. An answer with a number no food has, such as 0, is refused as a whole: the others may be shifted by one. One whose answer couldn't be true is remembered, and asked again only along with others, after 30 days at the earliest. When that happens to a food that only lacked a weight, the weight can be asked about again.
- **Two people at the same moment** both ask and both pay. The first answer that can be used stays, and both see it.

## Per day

A day has no single number for everyone, so **a total is always what one person eats who takes one serving of each of their dishes**, never a sum over dishes that nobody eats together.

- **Everyone has the same dishes that day:** one line, "~1,850 kcal · 86 g protein per person".
- **Someone has another dish, or isn't eating at a meal:** a line for each group of people with the same dishes: "For you and Mihai: ~1,850 kcal · 86 g protein", "For Ioana: ~1,600 kcal · 70 g protein". The same recipe is the same dish, also as someone's own.
- **Each dish** has its own number per serving.
- **A dish without numbers** (not estimated, or its recipe is deleted) is named by its meal: "lunch: calories not known", not "without lunch", which reads as if none were planned. No total when no dish has any, and none while the day is being planned.
- **Cooked meals count,** snacks too. What wasn't planned doesn't: this isn't a food diary.
- **Worked out on the phone** from the plan and the recipes it shows, like what a plan needs. So it is right at once after a change or Undo.
- **One serving each,** also when people have portions: the parts of someone with a calorie goal would tell their calories.
- **Your own day,** with a calorie goal: your parts × the calories per serving, only on your phone ([screens](design/pantry-plan-list.md#your-part-of-a-dish)).

## Not in this part

- Looking up barcodes ([#17](https://github.com/traista-eugen/merinde/issues/17)). It writes `product.nutrition` as described in [api.md](api.md#nutrition), and `label-read` then has to read saturated fat too. **Still to solve there:** a label for food that is already peeled or boned, such as peeled shrimps. The estimate for "shrimps" would take the shells off again.
- Correcting an estimate by hand.
- A recipe that wasn't saved because of an allergy has no numbers.
