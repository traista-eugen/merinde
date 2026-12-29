# 0013: A calorie goal the person types, kept private

- **Status:** accepted
- **Date:** 2026-12-29

## Context

A member wants to eat from the shared dish and keep to their own daily calories ([#132](https://github.com/traista-eugen/merinde/issues/132)). [Vision](../vision.md) said nutrition is shown, not coached, and [portions](../portions.md) allowed no targets. A calorie goal says something about a person's health, and is hard to take back once people have entered it.

## Options considered

1. **No goals:** show calories per serving; everyone does the maths themselves.
2. **Goal typed by the person.** The app only divides: goal, meal, serving.
3. **Goal worked out by the app** from sex, age, weight and the weight they want.

And where it is kept: only on the phone, or privately on the server.

## Decision

- **Option 2.** The app never proposes a goal, nor asks for weight or a reason.
- **On the server, in a table only that person can read.** On the phone only, a plan made by someone else couldn't count their portion.
- **Treated as health data** (GDPR Art. 9): a consent line of its own when it's turned on, deleted at once when it's turned off.
- **The AI gets one word per dish** (light, medium, hearty), and only when at least two people eat it. A number would give a single goal away: divided by the meal's share, it is the goal.
- **Adults only, by their own word, 1,200 to 4,500 kcal.** Below 1,200 the app asks to follow a doctor's plan and saves nothing.

## Consequences

- The non-goal becomes "no coaching": no advice, streaks, history, praise or warnings.
- The household sees each person's portion, because someone has to fill the plates. Together with the calories of the dishes, a goal can be worked out fairly closely over several meals. The consent line says so.
- Body data for suggested portions stays a separate decision ([#67](https://github.com/traista-eugen/merinde/issues/67)).
- The consent text needs a lawyer's review before households outside the family use it, like the rest of the [privacy](../portions.md#privacy) texts.
