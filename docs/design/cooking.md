# Cooking screens

_Approved by the user 2026-12-29. Stories: [#110](https://github.com/traista-eugen/merinde/issues/110), [#111](https://github.com/traista-eugen/merinde/issues/111), [#112](https://github.com/traista-eugen/merinde/issues/112), [#115](https://github.com/traista-eugen/merinde/issues/115), [#118](https://github.com/traista-eugen/merinde/issues/118). Rules and data: [cooking-times.md](../cooking-times.md). Nothing here is built._

Read from across the kitchen, with wet hands: large text, one main button, nothing small to hit.

Texts are put together from what the app knows about a step: its short name, minutes and number. So "Time's up: Roast", not "The chicken is ready".

## Cooking mode (full screen)

Opens from Start cooking on the recipe, the plan's meal menu or the reminder. The screen stays on.

| Part | |
|------|-|
| Top | × (Stop cooking, asks first), "Step 2 of 4" with "Ready at 19:00" under it, camera button (photos of this step, [#118](https://github.com/traista-eugen/merinde/issues/118)) |
| Progress | One bar per step, filled up to the current one. From 9 steps on: one bar for all |
| Step | Name (Display serif), then the text (Title 2 size; Title 3 with a running timer) |
| Amounts | Card with what this step uses, for the servings picked. Food that several steps use says "of 3 tbsp". Under it "Amounts for 4 servings. The screen stays on." |
| Photos | The step's photos, the first one large with its caption |
| Main button | "Done, next step" pinned at the bottom; "It's done" while this step's timer runs. A swipe goes back to look, without undoing anything |

### Timer

| State | Shows |
|-------|-------|
| Not started | "Start 1 h 20 min" as the main button, "Done, next step" under it |
| Running | Ring with the time left ("58:20", Figures) and "until 18:50"; +1 min, Stop. With photos on the step, a card instead of the ring |
| Meanwhile | Card: the step done alongside, "Salad", "15 min · start by 18:35", button "Step 3" |
| Another step is open | The running timers stay as a row of pills under the progress, the one that ends next first; a tap goes to its step |
| Ended | `AccentColor` card on top of whatever step is open: "Time's up: Roast", +1 min, It's done |
| Cooks meat, fish or eggs | "Times are estimates. Check that it's cooked through." above the main button, and "Check that it's cooked through." on the ended card |

### Other states

| Case | Shows |
|------|-------|
| Late | "Ready at 19:10 · 10 min late" in `Saffron` under the step number |
| No ready-by time | "Ready at about 18:40", counted from now |
| Recipe without step times | Steps and amounts as in the recipe, no timers; a line offers "Add step times" |
| Coming back | Opens at the same step, with the timers as they are |
| Another recipe is being cooked | "You're cooking Ciorbă de pui. Stop that?" Keep cooking / Stop it |
| Nothing may ring | Before the first timer: "This phone won't ring with Merinde closed", Allow / Go on |
| Largest text | Ring becomes a line of text; the amounts wrap; the main button stays pinned |
| VoiceOver | Reads the step, then the amounts; a timer reads "Roast, 58 minutes left", and says so at 5 minutes, 1 minute and the end |

### The end

"Enjoy!", "Roast chicken with salad · ready at 19:04". A tile "Take a photo of the dish" ([#117](https://github.com/traista-eugen/merinde/issues/117)), what goes from the pantry ("Chicken 1.6 kg → 0"), then **Cooked it** and "Change amounts", which opens the [Cooked it sheet](recipes.md#cooked-it-sheet-medium).

## Reminder

"Time to start: Roast chicken with salad", "Ready by 19:00. First: Season." Actions: Start cooking, In 10 minutes. Tap → recipe. When the start falls at night, it comes the evening before: "Start at 6:10 tomorrow: Cozonac", "Ready by 10:00. First: Dough."

## Lock Screen

The recipe's cover colour, white text. At most 160 pt high.

| State | Shows |
|-------|-------|
| Timers | Recipe name (serif) and "Ready at 19:00"; the timer that ends next: name, time left (large), bar; a second one, small, on the right; +1 min, Done |
| Ended | `AccentColor` background, `bell`, "Time's up: Potatoes", +1 min, Done |
| No timer | "Step 3 of 5", the step's name, Done |
| Large text | The second timer goes first, then the bar |
| Always On | Same layout on black, no fills; the system dims it |

## Dynamic Island

| State | Shows |
|-------|-------|
| Compact | Cover tile with the initial; time left in the cover colour, lightened to pass 4.5:1 on black. No timer: "step 3/5" |
| Minimal | Ring |
| Expanded | Tile, recipe name, "Ready at 19:00"; up to two timers; "Meanwhile: Salad"; +1 min, Done |

StandBy isn't drawn: it shows the Lock Screen view, larger.
