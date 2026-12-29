# Requirements

## MVP scope

Everything marked `mvp` in [brainstorm.md](brainstorm.md), delivered on iOS for the hackathon submission on **4 Nov 2026** (milestone M1).

### User stories

Format: _As a \<user\>, I want \<goal\> so that \<reason\>._
Each story becomes one GitHub issue; add the issue number once created.

#### Households and accounts

| ID | Story | Issue |
|----|-------|-------|
| US-01 | As a family member, I want to sign in with Apple or email so that my data is safe and synced across devices. | [#1](https://github.com/traista-eugen/merinde/issues/1) |
| US-02 | As a household owner, I want to create a household and invite family with a code or link so that we share one pantry, plan and list. | [#2](https://github.com/traista-eugen/merinde/issues/2) |
| US-21 | As a household member, I want to record my dietary needs and allergies so that every recipe and meal plan respects them. | [#28](https://github.com/traista-eugen/merinde/issues/28) |
| US-49 | As a household member, I want to set low saturated fat or a low glycemic index next to my other diets, so that recipes and plans suit how I eat. | [#129](https://github.com/traista-eugen/merinde/issues/129) |

#### Recipes

| ID | Story | Issue |
|----|-------|-------|
| US-03 | As a cook, I want to generate a recipe from a short prompt, using what's in our pantry, so that I don't start from a blank page. | [#3](https://github.com/traista-eugen/merinde/issues/3) |
| US-04 | As a cook, I want to ask for a change and have the same recipe update in place so that I don't lose track in a long chat. | [#4](https://github.com/traista-eugen/merinde/issues/4) |
| US-05 | As a cook, I want to create a variant when an ingredient is missing or I want something different, so that I keep the original and can switch between them. | [#5](https://github.com/traista-eugen/merinde/issues/5) |
| US-06 | As a cook, I want to see a recipe's history and undo a change so that experimenting is safe. | [#6](https://github.com/traista-eugen/merinde/issues/6) |
| US-07 | As a cook, I want a recipe to show which ingredients we have and which are missing, with a one-tap variant that avoids the missing ones. | [#7](https://github.com/traista-eugen/merinde/issues/7) |
| US-23 | As a cook, I want to change the number of servings so that quantities match how many people are eating. | [#30](https://github.com/traista-eugen/merinde/issues/30) |
| US-24 | As a cook, I want to mark recipes as favourites so that I can find and reuse them quickly. | [#31](https://github.com/traista-eugen/merinde/issues/31) |
| US-36 | As a cook, I want to adapt one cooking of a recipe to the amount I actually bought, so that nothing is wasted and the saved recipe stays as it is. | [#58](https://github.com/traista-eugen/merinde/issues/58) |
| US-43 | As a cook, I want every step of a recipe to say how long it takes and whether I have to stay with it, so that I know what to do when. | [#110](https://github.com/traista-eugen/merinde/issues/110) |
| US-45 | As a cook, I want to be led through a recipe step by step, with timers, so that I don't lose track with my hands full. | [#112](https://github.com/traista-eugen/merinde/issues/112) |
| US-46 | As a cook, I want the running timers on my Lock Screen and in the Dynamic Island, so that I can see how long is left without opening the app. | [#115](https://github.com/traista-eugen/merinde/issues/115) |
| US-47 | As a cook, I want my own photo on a recipe, so that I recognise it at once and see how it turns out in our kitchen. | [#117](https://github.com/traista-eugen/merinde/issues/117) |
| US-48 | As a cook, I want to add photos to the steps of a recipe, so that next time I can see how it should look at each stage. | [#118](https://github.com/traista-eugen/merinde/issues/118) |

#### Pantry

| ID | Story | Issue |
|----|-------|-------|
| US-08 | As a member, I want to add food by typing or speaking a quick list so that stocking the pantry takes seconds. | [#8](https://github.com/traista-eugen/merinde/issues/8) |
| US-09 | As a member, I want every pantry item to have a quantity and an expiry date, estimated if I don't enter one, so that we know what to use first. | [#9](https://github.com/traista-eugen/merinde/issues/9) |
| US-10 | As a cook, I want cooking a recipe to subtract its ingredients from the pantry so that stock stays accurate. | [#10](https://github.com/traista-eugen/merinde/issues/10) |
| US-25 | As a member, I want to correct the pantry in one step ("out of milk", "threw away the yoghurt") and say whether food was used or thrown away, so that stock stays trustworthy. | [#32](https://github.com/traista-eugen/merinde/issues/32) |
| US-26 | As a member, I want staples like salt, oil and spices tracked as have / low / out instead of exact amounts, so that I don't have to measure them. | [#33](https://github.com/traista-eugen/merinde/issues/33) |
| US-27 | As a household, we want to see what food we threw away and what it cost so that we waste less. | [#34](https://github.com/traista-eugen/merinde/issues/34) |
| US-31 | As a member, I want a reminder before food expires so that we use it in time. | [#39](https://github.com/traista-eugen/merinde/issues/39) |

#### Meal planning

| ID | Story | Issue |
|----|-------|-------|
| US-11 | As a planner, I want to plan meals and groceries for the next few days, choosing how many, using what expires soonest first, so that food doesn't go bad and I can shop once. | [#11](https://github.com/traista-eugen/merinde/issues/11) |
| US-12 | As a planner, I want the plan's missing ingredients added to the shopping list so that I don't have to write it myself. | [#12](https://github.com/traista-eugen/merinde/issues/12) |
| US-35 | As a cook, I want to cook a dish once and plan it for 2 or 3 days, like ciorbă, soup, a stew or a bake, so that I cook less often and still know what we're eating. | [#57](https://github.com/traista-eugen/merinde/issues/57) |
| US-51 | As a cook, I want to plan separate food for some of us at the same meal, so that one person's diet or taste doesn't change dinner for everyone. | [#133](https://github.com/traista-eugen/merinde/issues/133) |
| US-44 | As a cook, I want to set the hour a meal should be ready and be told when to start, so that we eat on time. | [#111](https://github.com/traista-eugen/merinde/issues/111) |

#### Shopping list

| ID | Story | Issue |
|----|-------|-------|
| US-13 | As a shopper, I want a shared list that updates live, where I can add items by hand and tick them off one-handed in the store. | [#13](https://github.com/traista-eugen/merinde/issues/13) |
| US-14 | As a shopper, I want ticked items added to the pantry automatically so that restocking needs no extra input. | [#14](https://github.com/traista-eugen/merinde/issues/14) |
| US-15 | As a shopper, I want to see which shop is cheapest for my current list, based on prices from all households. | [#15](https://github.com/traista-eugen/merinde/issues/15) |
| US-22 | As a shopper, I want to see who ticked each item on the shared list so that we don't buy things twice. | [#29](https://github.com/traista-eugen/merinde/issues/29) |
| US-28 | As a shopper, I want to know when buying some items at one shop and the rest at another is cheaper overall. | [#35](https://github.com/traista-eugen/merinde/issues/35) |
| US-29 | As a shopper, I want the list to work without signal in the store so that I can still tick items off. | [#36](https://github.com/traista-eugen/merinde/issues/36) |

#### Scanning

| ID | Story | Issue |
|----|-------|-------|
| US-16 | As a shopper, I want to scan a receipt and have the shop, items, quantities and prices read for me, then review and fix matches, so that the pantry and expenses update without typing. | [#16](https://github.com/traista-eugen/merinde/issues/16) |
| US-17 | As a member, I want to scan a product's barcode to see its name and nutrition. | [#17](https://github.com/traista-eugen/merinde/issues/17) |
| US-18 | As a member, I want to photograph an expiry date on a label so that the pantry item gets the right date. | [#18](https://github.com/traista-eugen/merinde/issues/18) |
| US-33 | As a shopper, I want discounts and loyalty-card prices on receipts taken into account so that spending and prices are correct. | [#41](https://github.com/traista-eugen/merinde/issues/41) |

#### Expenses and prices

| ID | Story | Issue |
|----|-------|-------|
| US-19 | As a household, we want to see our grocery spending per shop, week and month. | [#19](https://github.com/traista-eugen/merinde/issues/19) |
| US-20 | As a shopper, I want to see a product's price history across shops so that I notice price increases and cheaper options. | [#20](https://github.com/traista-eugen/merinde/issues/20) |
| US-32 | As a shopper, I want prices compared per kg or litre so that different pack sizes compare fairly. | [#40](https://github.com/traista-eugen/merinde/issues/40) |

#### Nutrition

| ID | Story | Issue |
|----|-------|-------|
| US-30 | As a member, I want to see nutrition per recipe serving and per planned day so that we eat balanced meals. | [#37](https://github.com/traista-eugen/merinde/issues/37) |
| US-38 | As a cook, I want to set how big each person's portion is, so that we cook the right amount and share it fairly. | [#60](https://github.com/traista-eugen/merinde/issues/60) |
| US-50 | As a household member, I want to set my own daily calorie goal and see how much of a shared dish is for me, so that I can eat with everyone and keep to it. | [#132](https://github.com/traista-eugen/merinde/issues/132) |

#### Admin

A website, only for the person who runs Merinde; its settings apply to all users. How it works: [architecture.md](architecture.md#web-admin); the page itself is [#76](https://github.com/traista-eugen/merinde/issues/76).

| ID | Story | Issue |
|----|-------|-------|
| US-40 | As the admin, I want a website only I can enter, so that app-wide settings are out of reach of households. | [#70](https://github.com/traista-eugen/merinde/issues/70) |
| US-41 | As the admin, I want to add, test, replace and remove each AI provider's API key, so that I don't need a deploy. | [#71](https://github.com/traista-eugen/merinde/issues/71) |
| US-42 | As the admin, I want several AI providers on at once and to choose the primary one for all users, so that I can switch when one is cheaper, better or down. | [#72](https://github.com/traista-eugen/merinde/issues/72) |

#### Demo

| ID | Story | Issue |
|----|-------|-------|
| US-34 | As a hackathon judge or a new user, I want to open a demo household full of sample data so that I can see the whole app in seconds. | [#42](https://github.com/traista-eugen/merinde/issues/42) |

## After the MVP

Portions per person; the plan is in [portions.md](portions.md).

| ID | Story | Issue |
|----|-------|-------|
| US-37 | As a parent, I want to add a child who has no phone or account to our household, so that their diet and allergies count and their portions are planned. | [#59](https://github.com/traista-eugen/merinde/issues/59) |
| US-39 | As a household member, I want the app to suggest my portion from my sex, age, weight and activity, so that I don't have to guess it. | [#62](https://github.com/traista-eugen/merinde/issues/62) |

## Out of scope for MVP

- The Android app (after the hackathon).
- EUR and shops outside Romania.
- Ideas still marked `new` in [brainstorm.md](brainstorm.md) until they're moved into the MVP.

## Non-functional requirements

- **Platforms:** native iOS for the hackathon, native Android after; no web or desktop, except the admin website ([0009](decisions/0009-web-admin.md)).
- **Market:** Romania first (RON), then Europe (EUR); money is always stored with its currency.
- **Users:** accounts and households; pantry, plan, list, recipe and expense data is shared within a household and private to it.
- **Performance:** every AI action shows progress; nothing blocks the app while the model works.
- **Security / privacy:** prices are pooled anonymously across households; receipts and photos stay private; receipt parsing drops personal data; GDPR privacy notice before opening to other households.
- **Languages:** English and Romanian, following the phone; AI output in the app language ([0006](decisions/0006-app-languages.md)).
- **Accessibility:** Dynamic Type and VoiceOver labels on every screen.
- **Design:** follows [docs/design](design/README.md).
