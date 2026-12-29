# Cooking times: ready by, step times and cooking mode

_2026-12-29. In the MVP ([#110](https://github.com/traista-eugen/merinde/issues/110), [#111](https://github.com/traista-eugen/merinde/issues/111), [#112](https://github.com/traista-eugen/merinde/issues/112)). Nothing here is built. Today a recipe has one total time, and its steps are plain text._

You say when the food should be ready; Merinde says when to start, then leads you through the steps with timers.

| Part | What | Needs |
|------|------|-------|
| 1 ([#110](https://github.com/traista-eugen/merinde/issues/110)) | A time for every step | Our own server ([#92](https://github.com/traista-eugen/merinde/issues/92)) |
| 2 ([#111](https://github.com/traista-eugen/merinde/issues/111)) | Ready by: when to start, with a notification | Meal plan ([#11](https://github.com/traista-eugen/merinde/issues/11)); works from the total time alone, better with part 1 |
| 3 ([#112](https://github.com/traista-eugen/merinde/issues/112)) | Cooking mode with timers | Part 1 |

## Example

Roast chicken with potatoes, ready by 19:00:

| Step | Time | You | At the latest |
|------|------|-----|---------------|
| 1. Season the chicken | 10 min | busy | 17:20 |
| 2. Roast | 80 min | free | 17:30 |
| 3. Peel and cut the potatoes, while 2 runs | 15 min | busy | 17:30 |
| 4. Rest the chicken | 10 min | free | 18:50 |

The steps add up to 115 minutes, but the dish takes 100, because step 3 happens during step 2. With 10 minutes to spare: **start at 17:10**.

## 1. Step times

- **Each step gets:** `minutes` (1–1440), `hands_off` (it runs on its own: oven, simmering, resting, marinating) and `during` (the number of an earlier hands-off step it is done alongside, or null).
- **Who sets them:** the AI, in every task that writes a recipe (new, change, variant, plan). `during` must point to an earlier hands-off step, otherwise `invalid_output`, as today.
- **Code works out the schedule:**
  - A step starts when everything before it has ended.
  - A step with `during` starts once that step has started and any others done alongside it have ended.
  - The total is when the last step ends; it replaces the AI's `total_minutes`. Hands-on time is the sum of the steps that aren't hands-off.
- **Servings** don't change the times by themselves: twice the soup isn't twice the time. The app says so when the servings are scaled.

### Data

- **`recipe_version.step_times`:** a new `jsonb` column, null for recipes saved earlier; one entry per step, checked against the number of steps. `content.steps` stays a list of texts, so the allergy check, history and older app versions keep working.
- **Older recipes** keep their total. "Add step times" asks the AI once for the times only and saves them on the same version, since the recipe itself doesn't change.
- Restoring a version copies its step times.

## 2. Ready by

### Rules

- **Start = ready by − total − 10 minutes to spare.** The AI's times are estimates, and people cook at different speeds.
- **Which time counts:** set on the meal → else the household's usual time for that meal → else none. No time means no notification.
- **Usual times** start empty, so nothing notifies until someone chooses. Suggested when choosing: breakfast 8:00, lunch 13:00, dinner 19:00.
- **Shown before saving:** "Start at 17:10", with the day if it's an earlier one ("Start Sunday at 21:00", for a marinade).
- **Too late:** "If you start now, it's ready at 19:40". No notification.

### What the user sees

| Where | Change |
|-------|--------|
| Plan, meal row | "Start at 17:10 · ready by 19:00"; tap the time to change it. In the menu: Ready by…, Who cooks |
| Recipe, More menu | "Ready by…": pick day, meal and time; it goes into the plan |
| Household sheet | Usual meal times |
| Notification | "Time to start: roast chicken", "Ready by 19:00. First: season the chicken." Actions: Start cooking, In 10 minutes. Tap → recipe |

### Data and notifications

- **`meal_plan_entry`:** `ready_at` (`time`, no zone, like `planned_on`: 19:00 means 19:00 at home) and `cook_id` (a member; null = whoever set the time). Once cook-once meals are in ([#57](https://github.com/traista-eugen/merinde/issues/57)), both move to `cooking`, because a pot is started once.
- **`household.meal_times`:** the usual time for each meal, or none.
- **The cook's phone schedules the notification itself**, as for expiry reminders ([#39](https://github.com/traista-eugen/merinde/issues/39)), and again whenever the plan or recipe changes.
- **Limit:** a phone learns about a time set on another phone only when Merinde is opened on it. Sending from the server needs the Apple Developer Program ([#25](https://github.com/traista-eugen/merinde/issues/25)). Until then the app tells whoever picks another cook.
- **iOS keeps 64 pending notifications.** Expiry reminders use up to 28 and a 7-day plan up to 21; timers get the rest.

### Edge cases

| Case | Behaviour |
|------|-----------|
| The start falls between 22:00 and 7:00 | Shown before saving; the notification comes the evening before at 20:00 |
| The recipe is changed or another variant is picked | Start time and notification move |
| The meal is removed, or marked as cooked | The notification goes |
| Leftovers from a pot | No start time; the meal says how to reheat |
| A phone in another time zone | Uses that phone's clock; fine for a household at home |
| Notifications are off | The plan still shows the start; one line offers to turn them on |

## 3. Cooking mode

- **Start cooking** opens from the recipe, the plan and the notification: one step at a time, large text, the amounts that step needs (scaled), the screen stays on.
- **Timers:** a hands-off step has a timer you start with a tap, since only you know when the pot went on. Several can run, each named after its step; +1 minute and stop on each.
- **Meanwhile:** while a timer runs, the app offers the steps marked `during` it.
- **Always on time:** a timer is stored as the moment it ends, with a notification scheduled for then, so it works with the app closed or the phone locked.
- **Ready at:** worked out again at each finished step: "Ready at 19:10 · 10 minutes late".
- **Coming back** continues where you were. The state stays on this phone, for one recipe at a time.
- **At the end:** "Cooked it", which subtracts from the pantry.
- **Safety:** times are estimates. On steps with meat, fish or eggs: "Check that it's cooked through".

## Later

- Two dishes for one meal, ending together.
- Others in the household see "Ioana is cooking, ready at 19:10".
- Timers on the Lock Screen and in the Dynamic Island (Live Activities).
- Learning how long you really take.
- "Take the meat out of the freezer" the day before.

## Tests

- **Schedule:** the example above; no `during`; two steps during the same one; a step alongside that lasts longer than the one it runs with; `during` pointing forward or to a hands-on step is refused.
- **Start time:** the day before, already late, a change of clocks, the usual time against the meal's own.
- **Notifications:** moved, removed, off, more than 64.
- **Timers:** the app closed, several at once, the phone's clock changed.
- **Older recipes:** no step times; "Add step times" doesn't make a version.

## Open questions

1. **Are 10 minutes to spare right?** Try it with the family.
2. **Can a timer ring in silent mode?** Ordinary notifications can't. Check what iOS allows and whether it needs the paid developer account.
3. **How good are the AI's times?** Compare models on this too ([#73](https://github.com/traista-eugen/merinde/issues/73)).

Screens: [#113](https://github.com/traista-eugen/merinde/issues/113).
