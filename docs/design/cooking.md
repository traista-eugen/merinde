# Cooking screens

_Approved by the user 2026-12-29. Stories: [#110](https://github.com/traista-eugen/merinde/issues/110), [#111](https://github.com/traista-eugen/merinde/issues/111), [#112](https://github.com/traista-eugen/merinde/issues/112), [#115](https://github.com/traista-eugen/merinde/issues/115), [#118](https://github.com/traista-eugen/merinde/issues/118). Rules and data: [cooking-times.md](../cooking-times.md). Built: cooking mode, also put aside, the reminder, Lock Screen and Dynamic Island, without photos._

Read from across the kitchen, with wet hands: large text, one main button, nothing small to hit.

Texts are put together from what the app knows about a step: its short name, minutes and number. So "Time's up: Roast", not "The chicken is ready".

## Cooking mode (full screen)

Opens from Start cooking on the recipe, the plan's meal menu or the reminder. The screen stays on until the last step is done.

| Part | |
|------|-|
| Top | × ([puts it aside](#put-aside)), "Step 2 of 4" with "Ready at 19:00" under it, camera button (photos of this step, [#118](https://github.com/traista-eugen/merinde/issues/118)), … with Stop cooking, which asks first: it also stops the timers |
| Progress | One bar per step, filled up to the current one. From 9 steps on: one bar for all |
| Step | Name (Display serif), then the text (Title 2 size; Title 3 with a running timer) |
| Amounts | Card with what this step uses, for the servings picked. Food that several steps use says "of 3 tbsp". Under it "Amounts for 4 servings. The screen stays on." When scaled: "These amounts are for 8 servings. Amounts and times in the text are for 4." |
| Allergies | On the first step the recipe's whole warning, then a pill on every step and at the end; a note on the ingredient itself. From the plan, "keep apart" when the other dish is for someone allergic to this one |
| Photos | The step's photos, the first one large with its caption |
| Main button | "Done, next step" pinned at the bottom; "It's done" while this step's timer runs: it ends the timer and finishes the step. A swipe goes back to look, without undoing anything |
| What comes next | After a step done alongside: the next one alongside it, else the step whose timer runs. The step after that only once that timer is done |

### Timer

| State | Shows |
|-------|-------|
| Not started | "Start 1 h 20 min" as the main button, "Done, next step" under it |
| Running | Ring with the time left ("58:20", Figures) and "until 18:50"; +1 min, Stop (back to "Not started"). With photos on the step, a card instead of the ring |
| Meanwhile | Card: the step done alongside, "Salad", "15 min · start by 18:35", button "Step 3" |
| Another step is open | The running timers stay as a row of pills under the progress, the one that ends next first; a tap goes to its step |
| Ended | `AccentColor` card on top of whatever step is open, also when its text is scrolled: "Time's up: Roast", +1 min, It's done. When another one ends too, it waits as a filled pill under the card |
| Cooks meat, fish or eggs | "Times are estimates. Check that it's cooked through." above the main button, and "Check that it's cooked through." on the ended card |

### Other states

| Case | Shows |
|------|-------|
| Late | "Ready at 19:10 · 10 min late" in `Saffron` under the step number |
| No ready-by time | "Ready at about 18:40", counted from now |
| Recipe without step times | Steps and amounts as in the recipe, no timers; a line offers "Add step times" |
| Coming back | Opens at the same step, with the timers as they are; put aside, it opens on the tabs with the bar |
| Someone changes or deletes the recipe | Nothing: cooking goes on with the version and servings it started with |
| Another recipe is being cooked | "You're cooking Ciorbă de pui. Stop that?" Keep cooking / Stop it. Asked over whatever tab is open |
| Nothing may ring | Before the first timer: "This phone won't ring with Merinde closed", Allow (opens Settings if it was refused before) / Go on. It asks right after the tap that starts the timer, which already runs |
| Start cooking from the reminder, but the plan can't be loaded | A message says why. After 2 minutes nothing opens any more |
| A timer rings with Merinde closed | Notification: "Time's up: Roast", with the recipe under it. A tap opens cooking mode |
| Largest text | Ring becomes a line of text; the amounts wrap; the main button stays pinned |
| VoiceOver | Reads the step, then the amounts; a timer reads "Roast, 58 minutes left", and says so at 5 minutes, 1 minute and the end |

### Put aside

× closes the screen and cooking goes on ([#168](https://github.com/traista-eugen/merinde/issues/168)).

| Part | |
|------|-|
| Bar | Above the tab bar, also on what a tab opens; not over sheets, and not while typing. Recipe name, then the timer that ends next ("Roast 58:20"), else "Step 3 of 5 · Salad", or "All steps are done", or "Couldn't save it" when "Cooked it" failed meanwhile. A tap goes back to the step |
| A timer ends | The bar turns `AccentColor`: "Time's up: Roast". A card with +1 min and It's done comes at the top, over sheets too, and stays until answered; × or a swipe up leaves it to the bar. A tap on its text opens cooking and closes any sheet that is open |
| Sound | The notification's, also with Merinde open. Without notifications the app rings itself, and the screen stays on until the last timer has rung |
| Another reminder is tapped | Cooking is put aside, so that what was tapped shows |
| Cooked it on the recipe | For the dish on the stove, the sheet is the one from the end: "You're cooking this now. Saving ends cooking and its timers." It closes by itself when it was saved at the end meanwhile |
| Start cooking for the dish on the stove | On the recipe and in the plan the button says "Back to cooking" and goes back to it |
| Nothing done since an earlier day, no timer running | "You were cooking Ciorbă de pui on Wednesday, December 30." Start cooking: Go on with it / Start again / Cancel. "Cooked it" on the recipe: I cooked that one / I cooked another one / Cancel. With another one, the old one stays aside |
| While "Cooked it" is being saved | Stop cooking is off |
| Largest text | The bar and the card stop growing at the second accessibility size |
| VoiceOver | The bar is one button: "Chicken ciorbă. Oven, 10 minutes left". The card can be left with the escape gesture |

### The end

"Enjoy!", "Roast chicken with salad · ready at 19:04". A tile "Take a photo of the dish" ([#117](https://github.com/traista-eugen/merinde/issues/117)), what goes from the pantry ("Chicken 1.6 kg → 0"), then **Cooked it** and "Change amounts", which opens the [Cooked it sheet](recipes.md#cooked-it-sheet-medium). What was picked there is kept, also when the app is closed. When nothing in the pantry changes, it says so and "Change amounts" is left out.

## Reminder

"Time to start: Roast chicken with salad", "Ready by 19:00. First: Season." Actions: Start cooking, In 10 minutes. Tap → recipe.

When the start falls between 22:00 and 7:00, it comes at the 20:00 before: "Start at 6:10 tomorrow: Cozonac" or "Start at 23:00 tonight: Cozonac", "Ready by 10:00. First: Dough." This early one has no actions.

## Lock Screen

The recipe's cover colour, white text. At most 160 pt high, so the bar is thin and the buttons are 34 pt high, 44 with large text.

| State | Shows |
|-------|-------|
| Timers | Recipe name (serif) and "Ready at 19:00"; the timer that ends next: name, time left (large), bar; a second one, small, on the right; +1 min, Done |
| Ended | Light `AccentColor` as background, also in the dark (white on the dark one is too faint), `bell`, "Time's up: Potatoes", under it "Check that it's cooked through." after meat, fish or eggs, +1 min, Done |
| All steps done | "All steps are done", until "Cooked it" |
| No timer | "Step 3 of 5", the step's name, Done. One with a timer that isn't started: Open |
| Large text | Only the timer that ends next, with two wide buttons |
| Always On | Same layout on black, no fills; the system dims it |

## Dynamic Island

| State | Shows |
|-------|-------|
| Compact | Cover tile with the initial; time left in the cover colour, lightened to pass 4.5:1 on black. No timer: "step 3/5". Ended: `bell` instead of the time |
| Minimal | Ring. No timer: cover tile. Ended: `bell` |
| Expanded | 160 pt with the camera's part, so four short lines: tile and recipe name; the two timers that end next, name and time side by side; "Meanwhile: Salad" and "Ready at 19:00"; +1 min, Done. Ended: "Time's up: Roast", under it the check or the other timer |

StandBy isn't drawn: a ring at the top (the minimal view); a tap shows the Lock Screen view, full screen.

## Alarm

From iOS 26, once allowed: the system's own full screen over the Lock Screen, or a banner while the phone is in use. Two short lines, iOS cuts the rest: "Time's up: Potatoes" and the recipe. After meat, fish or eggs the first one is "Cooked through? Roast". **+1 min** in the accent colour, and iOS's stop. Stopping only ends the ringing; the step stays open.
