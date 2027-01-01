# Recipe screens

_Approved by the user 2026-10-28. Stories: [#3](https://github.com/traista-eugen/merinde/issues/3)–[#7](https://github.com/traista-eugen/merinde/issues/7), [#10](https://github.com/traista-eugen/merinde/issues/10), [#28](https://github.com/traista-eugen/merinde/issues/28), [#30](https://github.com/traista-eugen/merinde/issues/30), [#31](https://github.com/traista-eugen/merinde/issues/31), [#37](https://github.com/traista-eugen/merinde/issues/37). Build day: 30 Oct._

The recipe is the document: no chat transcript, ever. A request either updates the current variant (new version) or creates a new variant.

## Recipe list (Recipes tab root)

| | |
|-|-|
| Title | "Recipes", large serif |
| Toolbar | Household button (left), `+` New recipe (right) |
| Content | `.searchable` list; each row: cover tile (46 pt, initial), name (Name style) with a heart if a variant is a favourite, meta line "2 variants · 50 min", pill: an allergy conflict ("Mihai: nuts", Beet) and an allergy nobody could check ("check: kiwi (Mihai)", Saffron) win over the pantry state ("Have all" Herb, "1 not enough" Saffron, "1 missing" Beet), for the servings picked on the recipe |
| Filter | Chips under search: All, Favourites ([#31](https://github.com/traista-eugen/merinde/issues/31)): recipes with a favourite variant. None yet: "No favourites yet", "Tap the heart on a recipe you want to cook again." |
| Order | Recently edited or cooked first |
| Row actions | Tap → Recipe, on the variant picked last, else a favourite, else the first; time and allergy pill are that variant's. Swipe: Add to plan, Favourite (marks that variant; Unfavourite unmarks all), Delete (confirm) |
| Working row | A recipe still being written shows at the top: the request in italics, "Writing…" with a `ProgressView`; tap opens the Recipe in its working state |
| Empty | `ContentUnavailableView`: book symbol, "No recipes yet", "Ask for anything: 'quick dinner with the spinach'.", button "New recipe" |
| No search results | `ContentUnavailableView.search` |

## New recipe (sheet, medium → large)

| | |
|-|-|
| Title | "New recipe", inline; Cancel (left) |
| Field | Multi-line, focused on open, mic button. Placeholder "What do you feel like?" |
| Suggestions | Chips that fill the field: "Use what's expiring", "Quick dinner", "Soup", "Vegetarian", "Kid-friendly" |
| Options | "Use what's in the pantry" toggle (on); Who's eating (member initials, all on; diets and allergies of those eating apply, [#28](https://github.com/traista-eugen/merinde/issues/28)); Servings stepper (starts at the portions of who's eating, together, and follows them until someone picks a number) |
| Footer | Line: "3 items expire in the next 2 days" when relevant |
| Action | "Write recipe" (`.borderedProminent`, full width), disabled while the field is empty |
| On tap | Sheet closes, Recipe pushes in its working state |

## Recipe (pushed)

Top to bottom, in one `ScrollView` on `Paper`:

1. **Cover header:** full-width block in the recipe's cover colour ([covers](design-system.md#recipe-covers)), extending under the toolbar. Title in white Display serif, wraps; faint large initial behind it.
2. **Meta line** inside the cover, white 88%: "50 min · uses 3 expiring" (with `clock`).
3. **Variant chips:** one per variant, then "+ Variant". One tap switches. "+ Variant" puts the cursor in the change bar, where Return then makes a variant. Long press, or More: Rename, Delete (asks first; not for the last one, also when someone else has just deleted the others). The page stays on its variant when another becomes a favourite. Off: `.bordered` tinted `Ink`; on: `.borderedProminent`. Favourite variants show a small heart.
4. **Allergy card** (only when the recipe conflicts with someone eating, [#28](https://github.com/traista-eugen/merinde/issues/28)): Beet-tinted with a Beet outline and `exclamationmark.triangle`: "Contains almonds", "Mihai is allergic to nuts.", buttons "Variant without almonds" and "Mihai isn't eating". The check runs in code against the allergy list, not only in the prompt. The ingredient row is tinted and says "Nuts · Mihai is allergic".
5. **Pantry card** (only if something is missing or not enough): "1 missing, 1 not enough", the names, buttons "Variant without them" and "Add to list" (what is lacking for the servings on screen; "On the list" once all of it is there; a food listed twice is added up). Saffron when nothing is missing outright. Not for a recipe that wasn't saved ([#7](https://github.com/traista-eugen/merinde/issues/7)).
6. **Servings** ([#30](https://github.com/traista-eugen/merinde/issues/30)): stepper; all quantities rescale with sensible rounding (whole eggs and pieces, or halves if the recipe has halves; 1 g steps under 10 g, 5 g under 100 g, 25 g above, 50 g from 1 kg; spoons in halves, and in ¼, ⅓, ½, ⅔, ¾ below one; cups in those parts at any size); "Scaled from 4" when changed. Steps aren't rescaled, so a line above them then says "Amounts and times in the steps are for 4 servings." ([with step times](#step-times) two lines). Never saved: the number is kept per variant while the app runs, or until a change gives the recipe another number of servings. Opened from the plan it starts at what is to be cooked there, and follows the plan until someone picks another number.
7. **Nutrition strip** ([#37](https://github.com/traista-eugen/merinde/issues/37)): kcal, protein, carbs, fat per serving; `~` when any ingredient is estimated. Tap → Nutrition section under the steps: per serving, saturated fat too, and per ingredient its calories and source (Open Food Facts, label or estimate), or why it isn't counted. When something that matters isn't, a line under the strip says what: "not counted: oil and parsley". While a food has no estimate, a card instead of the strip: "Work out nutrition", then "Working out nutrition…" with Stop, or why it failed with "Try again"; under a strip that lacks only a weight, "Work out the rest". "Nutrition can't be worked out" when nobody can tell. Always below the allergy cards. Two rows of two when the four numbers don't fit next to each other, else one below the other. An old version in History has the strip and the section, but no button. No colours for high or low ([rules](../nutrition.md)).
8. **Ingredients:** status symbol, quantity (Figures, semibold), name, note under the name ("You have 100 ml", "Missing", "Running low" for a staple, "Only enough with expired food"), expiry pill on the right for what goes bad within a week. Water, and "to taste" of something the pantry doesn't list, get no symbol. Use a `Grid` so the quantity column fits the widest entry ("1 legătură" in Romanian).
9. **Steps:** numbered, serif numbers in accent, Body text; with [times](#step-times) and [photos](#photos).
10. **Cooked it** (`.bordered`, full width) → Cooked it sheet ([#10](https://github.com/traista-eugen/merinde/issues/10)), using the scaled amounts.
11. **Footer:** "Version 2 of Original · edited by Ioana, 18:42". Tap → History.

| | |
|-|-|
| Toolbar | Favourite heart (per variant, [#31](https://github.com/traista-eugen/merinde/issues/31)), History (`clock.arrow.circlepath`), More (`ellipsis`): Add to plan, Ready by…, Cooked it, Share, Rename variant, Delete. Inline title appears once the big title scrolls away |
| Tab bar | Hidden on this screen (`.toolbar(.hidden, for: .tabBar)`), so the change bar owns the bottom edge |
| Change bar | Floating at the bottom (below) |
| Highlights | After an update, changed ingredients and steps get the `Highlight` background until the next change or leaving the screen |

### Step times

_Approved 2026-12-29 ([#110](https://github.com/traista-eugen/merinde/issues/110), [#111](https://github.com/traista-eugen/merinde/issues/111), [#112](https://github.com/traista-eugen/merinde/issues/112)). Built._

| | |
|-|-|
| Above the steps | "1 h 40 min in total · 25 min of work". **Start cooking** (`.borderedProminent`, full width, [cooking mode](cooking.md)). "Ready by…" as a text button, also in More ([sheet](pantry-plan-list.md#ready-by-sheet-large), with day and meal) |
| Under each step | Hands-on: `clock` "10 min". Runs on its own: `flame` "1 h 20 min · runs on its own". Done alongside: "15 min · during step 2". VoiceOver says "1 hour, 20 minutes" |
| Recipe saved earlier | Its total only, and a card: "This recipe only has a total time. It may leave out marinating or resting." Add step times; "Adding times…" while it works; when it fails, the reason and Try again. No new version. In the history, only the total |
| Servings changed | "The times are for 4 servings. 8 may take longer."; for fewer, only the first sentence. The line above the steps then only says "Amounts in the steps are for 4 servings." |

### Who takes how much

_Rules: [portions.md](../portions.md#set-by-hand) ([#60](https://github.com/traista-eugen/merinde/issues/60)). Follows the approved [Your part of a dish](pantry-plan-list.md#your-part-of-a-dish). Built._

| | |
|-|-|
| Under the servings | Only for a dish in the plan, when two or more eat it: "Ana 1½ · Mihai 1 · Ioana ¾", and "¾ serving left" when there is. Tap → the sheet. It goes by the number on the page |
| Too little cooked | "4 servings would be enough for everyone. With 3, each gets a bit less." |
| Sheet, medium | A row per person with their portion and "about 350 g", and the last one what is left. Below: "The grams are approximate, and of the raw ingredients in the recipe. No need to weigh anything." Nobody weighs the cooked dish |
| Grams can't be told | Only the portions, and no line about grams |
| Offline | The same: nothing is typed here |

### Photos

_Approved 2026-12-29 ([#117](https://github.com/traista-eugen/merinde/issues/117), [#118](https://github.com/traista-eugen/merinde/issues/118)). Rules: [recipe-photos.md](../recipe-photos.md). In the app, also in [cooking mode](cooking.md#cooking-mode-full-screen)._

| | |
|-|-|
| Cover | The photo fills the header under a dark gradient; title and meta stay white. A button on the photo: "Add a photo" or "Change", also in the More menu as "Photo of the dish". In lists and the plan it replaces the colour tile; without a photo the colour and initial stay |
| Adding a cover | Sheet: Take a photo, Choose from library, Use a photo from a step. Changing adds "Remove photo". Footnote: "Only your household sees it. Where you took it is removed from the photo, and the AI never gets it." |
| Which variants | With more than one: "Show it on": All variants, or Only "No eggs". Not asked when the variant has its own photo |
| Nothing else shows it | In the sheet: "The photo that is there now is deleted within a day after you change it, as nothing else shows it." Delete questions say when photos go too. "Use it as the cover?" on a step's photo: "With “For all variants”, the photo that is there now is deleted within a day…" |
| Placing | Black full screen, frame 4:3: drag, pinch to zoom, thirds grid; VoiceOver zooms with a swipe up or down and moves with actions; "Use photo", "Another photo". Cancel closes |
| On a step | 64 pt tiles under the time, then a camera tile until there are 5, or 60 in the variant; without photos only a small camera button. The whole photo is kept, without placing |
| Full screen | "Step 2 · Roast", "1 of 2 · Ana, 30 Oct"; swipe, zoom, the caption under it; Caption, Move, Cover, Delete. Always dark, also what opens from it |
| Caption | One line in a sheet, up to 120 characters; empty removes it |
| Move | The recipe's steps as a list, full ones greyed out, and Other photos |
| Waiting | `icloud.and.arrow.up` on the tile, "1 photo is waiting for internet" under the step |
| Couldn't be sent | `exclamationmark.icloud` in Beet on the tile; a tap says why (the server is full), with Try again and Remove. Above a limit it is sent and goes to Other photos |
| Cover on its way | Next to the button: "Sending the photo…", "Waiting to be sent" or "Couldn't be sent": a tap says why, with Remove photo, and Try again when the server is full |
| Someone chose another cover meanwhile | Card with your photo: "Someone changed the photo meanwhile", Use mine, Leave it |
| Cooked it | Row "Take a photo of the dish", then "Photo added" with its tile. Where it asks which variants, a dialog "Show it on" comes before the camera; the row or the dialog says when the photo that is there now goes |
| No access to the camera | "No access to the camera": Open Settings, Choose from library |
| Signing out | "1 photo isn't sent yet. Signing out deletes it." With receipts that aren't saved: one question, "1 photo and 2 receipts aren't saved yet. Signing out deletes them." |
| After a change | On top: "Changed: in a pan, no oven", "2 photos lost their step. They're below the steps." Then **Other photos** under the steps: "They stay here until you move them to a step or delete them." |
| Deleting | "Delete the photo?" "It's also in Original. Once deleted, it's gone for the whole household and can't be brought back." Only from this variant, Delete everywhere, Cancel. Used in one place: Delete, Cancel. Also said: "It's this variant's cover too." |
| Older versions | Their own photos, only to look at |
| VoiceOver | "Photo 1 of 2, step 2, Roast" and the caption |

### Change bar

| State | Shows |
|-------|-------|
| Idle | Field "Ask for a change…" with mic |
| Typing | Field outlined in accent, grows to 4 lines; row below: "New variant" (`.bordered`), "Update" (`.borderedProminent`, also the Return key) |
| Updating | Field shows the request in italics; "Updating Original…" with spinner and Stop. The recipe stays readable and scrollable |
| Making a variant | A new chip appears with a spinner and the start of the request; the bar shows the request and "Making a variant…" with Stop. One change at a time per recipe |
| Variant made | Switches to it. Line above the field: ✓ "No eggs · Yogurt instead of eggs" |
| Updated | Line above the field: ✓ "Version 2 · Cooked in a pan instead of the oven", Undo. Stays until the next change or leaving |
| Failed | Line above the field: "Couldn't update. Your recipe hasn't changed." Try again. Request kept in the field. When the answer can't be read, it may have been saved: "Look at the recipe before you try again" |
| Allergy | Line above the field: "Mihai is allergic to nuts. Your recipe hasn't changed.", and "Mihai isn't eating", which asks again for the others. Request kept |
| Changed meanwhile | Someone else saved a version first: the new one shows, with "Someone changed this recipe meanwhile. Look at it, then try again." |
| Offline | Field disabled, placeholder "Needs internet" |

- One floating container (`.safeAreaInset(edge: .bottom)`), `.bar` material, radius 28; `.glassEffect()` on iOS 26.
- Its text stops growing at the first accessibility size (AX1), so it doesn't cover the recipe.
- What came of a change shows only on the variant it is about, and VoiceOver reads it out. Text typed meanwhile stays in the field.
- Undo and Restore never replace a version someone else saved since: "Someone changed this recipe meanwhile."
- The change note lives here, not in the content, so it's visible wherever you've scrolled.
- Updating doesn't dim or lock the recipe. Leaving the screen keeps the job running; a toast offers "Open" when it's done.

### Working state (generating)

- Same layout, `.redacted(.placeholder)`: title, three chips, ingredient rows, step lines.
- Above it: the request in italics, and one status line from real data: "Using 23 pantry items · 3 expire soon".
- Stop in the toolbar. Change bar hidden.
- A new recipe with an allergy conflict isn't saved yet, so its card says so and the first button is "Write it without almonds": it asks again with that added. "Mihai isn't eating" asks again for the others. Both save the result when nothing conflicts.
- An allergy the app can't check (free text such as "kiwi"), or can't be sure of after an edit, gets a Saffron card on the recipe: "Merinde can't be sure about: nuts (Mihai)", read the ingredients and the labels. It stays as long as the server's check says so. Every list where a recipe is chosen says it in its row.
- When the recipes couldn't be checked again (offline, or an allergy was added since), a Saffron card says so on the recipe, its older versions, the list, the plan, Pick a recipe and Add to plan: "Allergy warnings may be out of date", with Try again. A new recipe that isn't saved because of an allergy gets the card, without the button, once someone's allergies change: only writing it again checks it.
- "Mihai isn't eating" is for that day. Nobody else is left out: someone who joins at any moment counts as eating, also between the warning and the tap, and after "Try again". When someone leaves the household, everyone counts again until the next tap, also in the plan: "Plan this meal again", a meal that wasn't planned, "Try again" and Undo.
- Opened from a planned meal, the recipe is for the meal's servings and leaves out whom the meal leaves out, as long as it is open. Everyone else counts, also who joined after it was planned, as in the meal's row in the plan. The Recipes list and Add to plan know nothing of it.
- **It follows the plan while it is open:** whoever is given this dish on another phone, or loses their own, counts at once, also in changes asked from the AI there, and also when they were tapped as "isn't eating" before. A dish that isn't in the plan any more is for everyone.
- **Switching variants:** a variant that the same meal has as another dish counts for those who eat that one: warnings, changes asked from the AI and "Cooked it". One that isn't planned there counts for the people of the opened dish. The stepper starts at the servings planned for the dish on screen. When two dishes of the meal have the same variant, it counts for the people of both.
- "Not eating: Mihai" with Undo names everyone left out, with or without allergies. With [separate food](../portions.md#6-separate-food-for-some-of-you) at the meal it names only those tapped on this page: the others have their own dish. Someone's own dish says "Only for Ioana".
- An older version in the history shows the same allergy cards, without their buttons.
- A saved recipe that breaks an allergy has "Mihai isn't eating" on its card; after it, a line says "Not eating: Mihai" with Undo. "Variant without almonds" makes that variant and switches to it. Under the steps: "Allergies are checked by the allergens stored with each ingredient. Still read the labels."

### Errors

| Case | Copy | Actions |
|------|------|---------|
| Generate failed | "Couldn't write this recipe" / "The connection dropped before it was finished." | Try again, Edit request |
| Model output unusable | "That didn't come out right" / "Merinde couldn't read the recipe it got back." | Try again |
| Edit failed | "Couldn't update. Your recipe hasn't changed." | Try again |
| Variant failed | "Couldn't make the variant. Your recipe hasn't changed." | Try again |
| List failed | "Couldn't load your recipes" full screen; as a row on top when there are recipes to show | Try again |
| Connection lost | "The connection dropped. Try again: nothing is done twice." | Try again |
| Offline | Change bar and "Write recipe" disabled, footnote "Needs internet" | — |

## History (sheet, large)

| | |
|-|-|
| Title | "History · Original" (current variant), Done |
| Rows | Newest first: "Version 3", change note, who and when ("Ioana · Today 18:42"). Version 1 says "Written from 'spinach pie with telemea'" |
| Current | Marked "Current" |
| Tap | Push read-only Version: the recipe as it was, with "Restore this version" (creates a new version; history is never lost) |
| Variant | A picker at the top switches whose history you see, when there is more than one |
| Undo | "Undo the last change" under the versions: same as restoring the previous version; also in the change bar right after an update ([#4](https://github.com/traista-eugen/merinde/issues/4)) |
| After restoring | The sheet closes; toast "Restored version 1 · Undo" |
| Failed | "Couldn't restore this version. Your recipe hasn't changed." The sheet stays open |

## Cooked it (sheet, medium)

Opens from the button under the steps or from More ([#10](https://github.com/traista-eugen/merinde/issues/10)); can be pulled up to full height.

| | |
|-|-|
| Title | "Cooked it", Cancel |
| Servings | Stepper, starts at the servings on the recipe page, or for the dish on the stove at those [it is cooked for](cooking.md#put-aside); amounts rescale |
| Rows | Each ingredient with the amount to subtract and what's left ("Spinach −500 g → out", "−3 → 3 left"), one line per pantry item it comes from; tap to skip ("Skipped"). Grey, without a toggle: "Not in the pantry", "Tracked roughly, so nothing is subtracted", "Can't tell how much of 400 g this is", "To taste, so nothing is subtracted" |
| Action | "Subtract from pantry" → toast "Subtracted 7 items · Undo"; "Someone used these already" when nothing was left. A planned meal can be marked without subtracting: "Mark as cooked". Cancel after a lost answer takes back what may have been saved. A failure stays in the sheet: "Couldn't save it. Try again." When only the mark on the planned meal fails: "Subtracted 7 items. The planned meal couldn't be marked as cooked. · Undo" |
| Which planned meal it marks | Here and at the end of [cooking mode](cooking.md#the-end). Opened from a planned dish: that dish or none. Already marked by someone, or gone: none, and never the dish that someone else has there with the same recipe. After switching to a variant that the meal has as another dish, the page is about that dish, and so is this. Opened from Recipes: of the dishes of that day with this recipe that aren't cooked yet, the one whose time is nearest to now, else none. Never one of a later day |
