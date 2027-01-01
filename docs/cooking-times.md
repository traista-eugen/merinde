# Cooking times: ready by, step times, cooking mode and Live Activity

_2026-12-29. In the MVP ([#110](https://github.com/traista-eugen/merinde/issues/110), [#111](https://github.com/traista-eugen/merinde/issues/111), [#112](https://github.com/traista-eugen/merinde/issues/112), [#115](https://github.com/traista-eugen/merinde/issues/115)). Built: step times ([api.md](api.md#recipes), [screens](design/recipes.md#step-times)), ready by ([api.md](api.md#meal-plan), [screens](design/pantry-plan-list.md#ready-by-sheet-large)) and cooking mode ([screens](design/cooking.md))._

You say when the food should be ready; Merinde says when to start, then leads you through the steps with timers.

| Part | What | Needs |
|------|------|-------|
| 1 ([#110](https://github.com/traista-eugen/merinde/issues/110)) | A time for every step | Our own server ([#92](https://github.com/traista-eugen/merinde/issues/92)) |
| 2 ([#111](https://github.com/traista-eugen/merinde/issues/111)) | Ready by: when to start, with a notification | Meal plan ([#11](https://github.com/traista-eugen/merinde/issues/11)); works from the total time alone, better with part 1 |
| 3 ([#112](https://github.com/traista-eugen/merinde/issues/112)) | Cooking mode with timers | Part 1 |
| 4 ([#115](https://github.com/traista-eugen/merinde/issues/115)) | The timers on the Lock Screen and in the Dynamic Island | Part 3 |

## Example

Roast chicken with salad, ready by 19:00:

| Step | Time | You | At the latest |
|------|------|-----|---------------|
| 1. Season the chicken | 10 min | busy | 17:20 |
| 2. Roast | 80 min | free | 17:30 |
| 3. Make the salad, while 2 runs | 15 min | busy | 18:35 |
| 4. Rest the chicken | 10 min | free | 18:50 |

The steps add up to 115 minutes, but the dish takes 100, because step 3 happens during step 2. With 10 minutes to spare: **start at 17:10**.

## 1. Step times

- **Each step gets:**
  - `name`: 1–3 words, such as "Roast". Timers, "meanwhile" and the notification are put together from it.
  - `minutes`: 1–1440. What is outside counts as the nearest, and a name is cut at 40 characters, for the same reason as `during` below.
  - `hands_off`: it runs on its own (oven, simmering, resting, marinating).
  - `during`: the number of the hands-off step it is done alongside, or null.
  - `uses`: the ingredients it needs, for the amounts in cooking mode: places in the ingredient list of the same answer, counted from 1, not the `i…` references of the version before. A number that doesn't exist is dropped. An ingredient that several steps use shows its whole amount as "of 3 tbsp", because only the step's text says how much goes in when.
  - `cook_through`: raw meat, fish or eggs are cooked in it, so the app says to check.
- **Who sets them:** the AI, in every task that writes a recipe (new, change, variant, plan). `during` must point to the nearest earlier step that has no `during` itself, and that step must be hands-off. Otherwise it counts as null, so one wrong number doesn't throw away a whole week's plan: the dish takes longer on paper and the start comes earlier, never too late. Looser rules would let the cook be in two places at once.
- **Oven:** in new recipes a baking step gives its temperature in °C, and heating the oven is a hands-off step of its own, counted in the total. A change leaves the oven steps it doesn't touch as they were.
- **Code works out the schedule:**
  - A step starts when everything before it has ended.
  - A step with `during` starts once that step has started and any others done alongside it have ended.
  - The total is when the last step ends; it replaces the AI's `total_minutes`. Hands-on time is the sum of the steps that aren't hands-off.
- **Servings** don't change the times by themselves: twice the soup isn't twice the time. The app says so when the servings are scaled.

### Data

- **The AI returns one object per step,** the text with the fields above, so there is always one time per step. The server splits them when saving. The allergy check gets the step texts as before; `name` isn't checked, since the text it sums up is.
- **Changes and variants** get the current step fields and the calculated total in the prompt; a step that stays the same keeps its times.
- **Longer answers:** raise `MaxTokens` in all four tasks, and time a full week against the 120-second limit.
- **`recipe_version.step_times`:** a new `jsonb` column, null for recipes saved earlier; one entry per step, checked against the number of steps. `content.steps` stays a list of texts, so the allergy check, history and older app versions keep working.
- **When it's there, the total comes from it,** not from `content.total_minutes`.
- **Everything that saves a version passes it on:** new recipe, variant, change, plan, restore.
- **Older recipes** keep their total, which may leave out marinating or resting. So the start then says "about", with "Add step times" next to it.
- **"Add step times"** asks the AI once for all the fields above, one entry per existing step in the same order; another number of steps is `invalid_output`. It saves them on the same version, since the recipe itself doesn't change. Versions can't be updated today: members get update on this column only, and only while it is null.

## 2. Ready by

### Rules

- **Start = ready by − total − 10 minutes to spare.** The AI's times are estimates, and people cook at different speeds.
- **Which time counts:** set on the meal → else the household's usual time for that meal → else none. "No set time" on a meal turns the usual one off for it. No time means no notification.
- **Usual times** start empty, so nothing notifies until someone chooses. Suggested when choosing: breakfast 8:00, lunch 13:00, dinner 19:00.
- **Shown before saving:** "Start at 17:10", with the day if it's an earlier one ("Start Sunday at 21:00", for a marinade).
- **Real minutes:** the time is counted back, not read off the clock, so it is right on the night the clocks change.
- **Too late:** "If you start now, it's ready at 19:40", with the 10 minutes to spare. No notification.

### What the user sees

| Where | Change |
|-------|--------|
| Plan, meal row | "Start 17:10 · ready 19:00"; tap the time to change it. In the menu: Ready by…, Who cooks |
| Recipe, above the steps and in More | "Ready by…": pick day, meal and time; it goes into the plan |
| Household sheet | Usual meal times |
| Notification | "Time to start: Roast chicken with salad", "Ready by 19:00. First: Season." Actions: Start cooking, In 10 minutes. Tap → recipe |

### Data and notifications

- **`meal_plan_entry`:**
  - `ready_at`: `time`, no zone, like `planned_on`: 19:00 means 19:00 at home. Null = the usual time.
  - `no_ready_time`: true = none for this meal, even with a usual time. Setting a time clears it.
  - `cook_id`: a member. The server fills in whoever plans it in an empty place, or sets the time of a meal without a cook, unless they pick someone. Null, as after that person leaves = every member's phone.
- **Replacing a meal:** `plan_meals` carries all three over when another recipe or variant is picked. `PATCH /v1/plan/{id}` sets them: the time for all [dishes](portions.md#6-separate-food-for-some-of-you) of the meal, the cook for that one. Undo of a removal puts them back.
- **With cook-once meals** ([#57](https://github.com/traista-eugen/merinde/issues/57)) they move to `cooking`, because a pot is started once. If the pot moves to another meal, its own time is dropped and the usual one counts. A cooking adapted with AI ([#58](https://github.com/traista-eugen/merinde/issues/58)) gets its own `step_times`.
- **`household.meal_times`:** the usual time for each meal, or none. Any member can change them (`set_meal_times`; the name stays the owner's), and a change sends a live update.
- **The cook's phone schedules the notification itself**, as for expiry reminders ([#39](https://github.com/traista-eugen/merinde/issues/39)), and again whenever the plan or recipe changes.
- **Only its own kind:** a reschedule clears only the pending notifications of the kinds it replaces (`SystemNotifications.replace`), so running timers and starts stay when the pantry changes.
- **In 10 minutes** is kept on the phone by meal, and goes when the meal does, or when it is moved to a later start.
- **Limit:** a phone learns about a time set, moved or removed on another phone only when Merinde is opened on it; until then the old notification still comes. Sending from the server needs the Apple Developer Program ([#25](https://github.com/traista-eugen/merinde/issues/25)). The app says so when you pick another cook.
- **Limit:** turn notifications off in iOS Settings before 20:00 and on again after, without opening Merinde, and there is no reminder for a start that night: iOS doesn't say that the evening one was never shown.
- **Limit:** at a meal with [several dishes](portions.md#6-separate-food-for-some-of-you), a dish that is saved again after its reminder, such as for one more person, has a new id. The phone doesn't know it was told then, so a second reminder can come for the meal's next start.
- **iOS keeps 64 pending notifications.** Expiry reminders use up to 28 and a 7-day plan up to 21, one per meal even with [several dishes](portions.md#6-separate-food-for-some-of-you); timers get the other 15.

### Edge cases

| Case | Behaviour |
|------|-----------|
| The start falls between 22:00 and 7:00 | Shown before saving. The notification comes at the last 20:00 before the start and says when: "Start at 6:10 tomorrow: …", or "Start at 23:00 tonight: …". It has no actions; a tap opens the recipe. It is the only one: nothing comes at the start itself. If the start moves after that 20:00, or was only set then, the notification comes at the start. The phone remembers which starts it told about the evening before |
| A notification is still on the Lock Screen and the meal is cooked, moved, removed or someone else's now | It goes once the app has read the plan |
| The recipe is changed or another variant is picked | Start time and notification move |
| The meal is removed, or marked as cooked | The notification goes |
| Leftovers from a pot | No start time; the meal says how to reheat |
| A phone in another time zone | Uses that phone's clock; fine for a household at home |
| Notifications are off | The plan still shows the start; one line offers to turn them on |

## 3. Cooking mode

- **Start cooking** opens from the recipe, the plan and the notification: one step at a time, large text, the amounts that step needs (scaled), the screen stays on.
- **Timers:** a hands-off step has a timer you start with a tap, since only you know when the pot went on. Several can run, each named after its step; +1 minute and stop on each.
- **Meanwhile:** while a timer runs, the app offers the steps marked `during` it.
- **Always on time:** a timer is stored as the moment it ends, with a notification (or alarm, [part 4](#4-lock-screen-and-dynamic-island)) scheduled for then, so it works with the app closed or the phone locked.
- **Done** ends the timer and finishes its step. **Stop** puts the timer back to not started.
- **After a step done alongside** comes the next one alongside the same step, else the step whose timer runs. The step after that opens only once that timer is done.
- **If someone changes or deletes the recipe,** cooking goes on with the version and servings it started with, kept on the phone.
- **The clock decides:** whether a timer has ended is worked out from the stored moment, never counted in memory. If the phone's clock is set by hand, the timer follows the new clock.
- **Two timers at most** run together in practice, because of the rule for `during`.
- **Ready at:** worked out again at each finished step, and as time passes: "Ready at 19:10 · 10 minutes late".
- **Coming back** continues where you were. The state stays on this phone, for one recipe at a time, and goes when you sign out.
- **Put aside:** × closes the screen, and the place, the timers and the allergy checks go on behind [a bar over the tabs](design/cooking.md#put-aside). Stopping is a choice of its own.
- **Subtracted once:** what "Cooked it" sends is kept with the state, under one batch id, so a second tap or a lost answer changes nothing more ([api.md](api.md)). "Cooked it" on the recipe's page is the same one, when it is about the dish on the stove, and once saved it never saves again.
- **What is on the stove:** this recipe's page is about it, unless both were opened from a meal and those are two different ones. Begun from Recipes, that is any page of the recipe, since no meal tells two pots apart. The same dish saved again in the plan, under a new id, is the same one.
- **Start cooking on such a page goes back to it,** without a question, with the servings it was begun with. Left on an earlier day with no timer running, only the cook knows whether it is still that pot: Start cooking and "Cooked it" ask first, and without that yes the old day's dish isn't marked. The day is that of the last thing done: its beginning, a step finished, a timer, or the answer that it is this pot. Looking doesn't count, nor does opening a step.
- **Cooked it marks this dish or none,** by the [same rule as the sheet](design/recipes.md#cooked-it-sheet-medium). Begun from Recipes, the day is the one cooking began. After midnight the server is asked about last night's dish, so it is still marked, but not when someone has marked it already.
- **No "Time to start"** for the dish on the stove, nor for those of its meal that start later. One that starts earlier still has its reminder. Put aside, only the dish on the stove is left out: the cook may be anywhere.
- **Allergies:** the recipe's warnings come along and are checked again with the allergies known now. They are kept with the allergies they were checked for, those known when the recipes were last asked for; any newer one shows as "check". If it isn't known who eats, everyone counts.
- **After an update of the app,** what was being cooked goes on: new fields in the kept state are optional, and a test reads a file of the first version.
- **At the end:** "Cooked it", which subtracts from the pantry.
- **Safety:** times are estimates. On steps with `cook_through`: "Check that it's cooked through".
- **Without step times:** the steps one by one, no timers, and "Add step times".

## 4. Lock Screen and Dynamic Island

_Built ([#115](https://github.com/traista-eugen/merinde/issues/115))._ One Live Activity per cooking, not one per timer, so it stays readable next to other apps' activities.

| Where | Shows |
|-------|-------|
| Lock Screen | Recipe name on its cover colour; the timer that ends next, large, with a progress bar and its name ("Roast"); a second timer, smaller; "Ready at 19:00"; buttons **+1 min** and **Done**. At most 160 pt high, or iOS cuts it off; with large text the second timer goes first |
| Dynamic Island, compact | Left the cover tile with its initial, right the countdown |
| Dynamic Island, minimal (another app is there too) | A countdown ring |
| Dynamic Island, expanded (touch and hold) | The two timers that end next, "Meanwhile: Salad", when the food is ready, the same buttons |
| StandBy | The ring at the top; a tap shows the Lock Screen view, full screen |
| No timer running | "Step 3 of 4", its name, when the food is ready, and **Done**. For a step whose timer hasn't been started **Open** instead, which opens the app: one tap mustn't finish a roast |

- **Look:** the app's own colours, serif title and symbols from the [design system](design/design-system.md); system materials and animations. The bar and ring are the system's, because only those move by themselves.
- **Runs by itself:** the system draws the countdown from the end time, so it's right with the app closed. No server or push.
- **The app writes, the extension draws:** all texts are put together in the app, in its language, and go along in the state. "Ready at 19:00" is as of the last time the app looked: every minute while it's open, and with each button.
- **A timer ends:** the activity's `staleDate` is the end of the next timer, so it changes to "Time's up: Roast" without the app. Two limits of iOS, only push gets around them. A timer that runs up to them stops at 0:00 and rings on time; only the text is late:
  - It works once. For a later timer the text catches up when the app or one of our buttons runs, including Stop on the alarm.
  - Never sooner than 2 minutes after the last change, so after +1 min the text comes a minute late.
- **Rings in silent mode on iOS 26 and later:** AlarmKit, after asking once with the first timer. Scheduled for a fixed time, never as an AlarmKit countdown, which would bring a second activity. It replaces the timer's notification: both would ring. Its text names the recipe too, and after meat, fish or eggs asks "Cooked through? Roast" first. Refused, or iOS 17–25: the notification. The same when iOS takes no alarm for one timer, as with too many; with notifications off the app then warns, keeps the screen on, and rings itself for that one.
- **Buttons** are `LiveActivityIntent`s: they run in the app's process without opening it; iOS starts the app unseen when it's closed, which takes a few seconds. The app then reads what is being cooked from its file. On a locked iPhone they first ask to unlock. A tap anywhere else opens the current step.
- **Done there doesn't mark warnings as seen:** the cooking screen still shows them in full.
- **Each button carries the cooking and step it is shown with.** Is that step done, or something else being cooked, nothing changes. +1 min counts from now if that timer has ended, and moves the alarm or notification and `staleDate` too. Done ends that timer and finishes its step; with none running it finishes the current step, but never one whose timer hasn't been started or was stopped since.
- **Start:** iOS lets an app start one only while it's open (or from such an intent), so it begins with Start cooking. From the notification, that action opens the app.
- **End:** "Cooked it" or Stop cooking, with `.immediate`; otherwise it stays on the Lock Screen for up to 4 hours.
- **After 8 hours** iOS ends an activity and may leave it on the Lock Screen for 4 more. The timer still rings. While the old one is still there, opening the app replaces it with a new one.
- **Swiped away it stays away,** also after the app was closed. A new one only comes once something is done in the cooking after iOS must have taken the old one away: after those 8 hours, or a restart of the iPhone. Turned off in Settings and on again, it's back as soon as the app is opened. Only if iOS closed the app in between, nothing tells the two apart any more: then it counts as swiped.
- **None for a forgotten pot:** left since an earlier day, no new one begins, until something is done.
- **Optional:** swiped away, or turned off in Settings, the timers still ring. If alarms and notifications are both off, nothing rings with the app closed; the app says so before the first timer.
- **Needs:** a widget extension, `NSSupportsLiveActivities`, `NSAlarmKitUsageDescription`, and code shared between app and extension. The state stays under 4 KB: only the steps on show, not the whole recipe. For a real iPhone the extension has its own App ID, `app.merinde.ios.live`; no capability, no push key.

Sources: [Live Activities][live], [AlarmKit][alarm], [LiveActivityIntent][intent].

## Later

- One set of steps for two dishes of the same meal. Until then each dish has its own start for the same ready-by time ([portions.md](portions.md#6-separate-food-for-some-of-you)).
- Others in the household see "Ioana is cooking, ready at 19:10".
- "Time to start" as a scheduled Live Activity (iOS 26).
- Learning how long you really take.
- "Take the meat out of the freezer" the day before.

## Tests

- **Schedule:** the example above; no `during`; two steps during the same one; a step alongside that lasts longer than the one it runs with. Counts as null: `during` pointing forward, to a hands-on step, to a step that has a `during` itself, or past a step without one.
- **Start time:** kept when the meal's recipe is replaced or a removal undone, the day before, at night, already late, a change of clocks, the usual time against the meal's own.
- **Notifications:** moved, removed, a pantry change while timers run, off, more than 64.
- **Timers:** the app closed, several at once, the phone's clock changed.
- **Live Activity:** none, one and two timers; one and two timers that end with the app closed; buttons with the app closed, the phone locked, and after the timer has ended; swiped away; turned off; the alarm refused; iOS 17 and 26; an iPhone without a Dynamic Island.
- **Ingredients of a step:** a number that doesn't exist, one used by several steps, scaled servings.
- **Older recipes:** no step times; "Add step times" doesn't make a version.

## Open questions

1. **Are 10 minutes to spare right?** Try it with the family.
2. **Lock Screen and alarms on a real iPhone:** a simulator can't show silent mode, the unlocking before a button, Always On, StandBy or how VoiceOver reads the card. "+1 min" on the alarm itself needs an app signed with a team. Does a free account do?
3. **How good are the AI's times?** Compare models on this too ([#73](https://github.com/traista-eugen/merinde/issues/73)).

Screens: [design/cooking.md](design/cooking.md), [recipes.md](design/recipes.md#step-times), [pantry-plan-list.md](design/pantry-plan-list.md#ready-by-sheet-large) ([#113](https://github.com/traista-eugen/merinde/issues/113)).

[live]: https://developer.apple.com/documentation/activitykit/displaying-live-data-with-live-activities
[alarm]: https://developer.apple.com/documentation/alarmkit/scheduling-an-alarm-with-alarmkit
[intent]: https://developer.apple.com/documentation/appintents/liveactivityintent
