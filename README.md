# Merinde

> A household food app: AI recipes you refine in place, meal plans that use what you have before it expires, and a shared shopping list that knows which shop is cheapest.

**Status:** planning. Native iOS app first (Android after), built with Meta's Muse models for the Meta Global AI Developer Hackathon (submission due 4 Nov 2026). Launching in Romania.

## Docs

- [Vision](docs/vision.md): why this exists and for whom
- [Brainstorm](docs/brainstorm.md): raw ideas and open questions
- [Requirements](docs/requirements.md): MVP scope as user stories
- [Architecture](docs/architecture.md): stack and system design
- [Backend](docs/backend.md): our own Go backend, plan and order of work; the code is in [server/](server/README.md)
- [Your own server](docs/server.md): from renting one to both phones signed in
- [The app on your phones](docs/testflight.md): through TestFlight
- [What the iOS app needs from the backend](docs/ios-backend-contract.md): calls, errors and behaviour a new backend must keep
- [AI models](docs/ai-models.md): which AI providers and models we use, the gateway's rules, and what they cost
- [Nutrition](docs/nutrition.md): where the numbers come from, what counts, and when the AI is asked
- [Design](docs/design/README.md): navigation, screens, design system and mockups
- [Portions](docs/portions.md): plan for cook-once meals, adapting to what you bought, portion sizes per person, a private calorie goal, and separate food at the same meal
- [Cooking times](docs/cooking-times.md): plan for step times, "ready by" with a start reminder, cooking mode, and timers in the Dynamic Island
- [Recipe photos](docs/recipe-photos.md): your own photos on recipes and their steps, and how they are stored
- [Pricing](docs/pricing.md): research on what a subscription should cost, with a calculation you can rerun; not a decision
- [Roadmap](docs/roadmap.md): milestones
- [Decisions](docs/decisions/): why we chose what we chose
- [Workflow](docs/workflow.md): how work is tracked
