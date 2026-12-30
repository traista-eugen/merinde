# What a subscription should cost

_Research, 30 Dec 2026. Not a decision, and nothing here is in the requirements. Not tax or legal advice._

Every calculated number comes from [research/pricing.py](research/pricing.py). Change the assumptions at its top and run `python3 docs/research/pricing.py`.

**Marks:** [M] measured with Muse Spark 1.3 (for Muse Ember's row, with Ember) on 30 Dec 2026, a few requests each; [E] estimate from [ai-models.md](ai-models.md), never measured; [S] from the source linked [below](#sources); [A] assumed by us.

## Recommendation

**One subscription for the whole household: 29.99 lei a month or 249.99 lei a year** (€5.99 or €49.99). Everything free for 14 days; after that the app stays free without the AI.

| Price | Month | Year | Reaches us per month: paid monthly / yearly | Left after AI, normal use: monthly / yearly |
|-------|-------|------|------|------|
| Cheaper | 19.99 lei, €3.99 | 149.99 lei, €29.99 | 14.04 / 8.78 lei | 5.95 / 0.69 lei |
| **Recommended** | **29.99 lei, €5.99** | **249.99 lei, €49.99** | **21.07 / 14.63 lei** | **12.98 / 6.54 lei** |
| Dearer | 39.99 lei, €7.99 | 349.99 lei, €69.99 | 28.09 / 20.49 lei | 20.00 / 12.40 lei |

- **Why this one:** a normal household costs us 8.09 lei (€1.51) a month in AI. Keeping half of what Apple pays us needs 23.03 lei a month. At this price we keep 62% of it from who pays monthly and 45% from who pays yearly. It sits in the middle of [similar apps](#similar-apps).
- **Cheaper** works only with a cheaper AI model: paid yearly, almost nothing is left with Muse Spark.
- **Dearer** is what Samsung Food asks per month in Romania. Better as a later step for new customers than as a start.
- "Left" is before fixed costs, income tax, bookkeeping, advertising, refunds and our own time.

**What would change it:**

1. **The AI model.** With one of the small models a normal month would cost under 2 lei instead of 8, even with twice the tokens, if the quality is good enough. Then 19.99 lei works too.
2. **Real use.** The number of actions is assumed. If AI use needs twice the tokens, 1.67 lei is left instead of 9.76.
3. **How many pay for a year.** 6.54 lei is left per month instead of 12.98. We assume half.

## Use per household and month

All [A]: nobody has used the app for a month yet. Check against `ai_usage` after a few weeks.

| Action | Light | Normal | Heavy | Why, for normal |
|--------|-------|--------|-------|-----------------|
| Week plan, 14 meals | 2 | 4.3 | 8.7 | Once a week. Heavy: 28 meals a week |
| New recipe | 2 | 6 | 20 | One or two a week besides the plan |
| Change a recipe | 1 | 6 | 20 | Every second meal idea needs a small change |
| Variant | 1 | 3 | 10 | Something is missing, now and then |
| Dinner with a separate dish | 0 | 2 | 8 | One person eats differently |
| Food typed or spoken | 8 | 20 | 60 | About five times a week |
| Receipt | 3 | 8 | 16 | Two shopping trips a week |
| Label (expiry date) | 2 | 8 | 30 | Two a week; the rest is estimated |
| Nutrition, about 14 foods | 1 | 4 | 8 | New foods only, so it falls over time |
| "Make me another": recipe / week plan | 0 / 0 | 4 / 1 | 20 / 6 | A few a month |
| **AI cost, lei (EUR)** | **2.44 (0.46)** | **8.09 (1.51)** | **23.91 (4.47)** | |

The cost includes 10% for failed and stopped requests [A], and 21% VAT on our own bills that we may not get back [A, see [accountant](#for-an-accountant)].

## AI cost per action

Tokens only, Muse Spark 1.3 at $1.25 in and $4.25 out per 1M [S]; $1 is 5.02 lei [S].

| Action | In / out | USD | |
|--------|----------|-----|-|
| New recipe; change; variant | 1,627 / 3,172; 2,159 / 2,956; 2,535 / 2,920 | 0.016; 0.015; 0.016 | [M] |
| Week plan, asked for in 3 parts | 12,548 / 15,875 | 0.083 | [M], the parts [A] |
| Dinner with a separate dish, and its variant | 6,253 / 7,214 | 0.039 | [M] once, at medium effort |
| Food as text | 1,296 / 1,008 | 0.006 | [M], middle of a wide range |
| Receipt; label | 6,000 / 3,000; 2,000 / 400 | 0.020; 0.004 | [E] |
| Nutrition, about 14 foods | 1,044 / 4,623 | 0.021 | [M] |

**Regenerations** (with failures and VAT):

| One more | lei | | In a normal month | lei in all |
|----------|-----|-|-------------------|-----|
| Recipe | 0.10 | | None | 7.12 |
| Whole week plan | 0.56 | | A few: 4 recipes, 1 plan | 8.09 |
| One of its 3 parts | 0.19 | | Many: 20 recipes, 6 plans | 12.52 |

So let people regenerate recipes freely, and offer "only these days" before "the whole week".

**Other models:** lei per month. **Token use is measured only for the two Muse models** (Ember's photos at twice Spark's estimate [A]). Ember's week is counted in 3 parts, Spark's as one request, so in parts Spark would cost more than here. For the others the range is 0.7 to 2 times Spark's tokens [A], and quality isn't tested.

| Model | Light | Normal | Heavy |
|-------|-------|--------|-------|
| Muse Spark 1.3 (measured) | 2.44 | 8.09 | 23.91 |
| Claude Haiku 5.5, GPT-6 Luna | 0.19–0.53 | 0.62–1.77 | 1.84–5.24 |
| Gemini 3.1 Flash-Lite | 0.54–1.55 | 1.81–5.17 | 5.36–15.32 |
| Gemini 3.5 Flash-Lite | 0.87–2.49 | 2.90–8.29 | 8.61–24.59 |
| GPT-6.1 Terra | 1.86–5.33 | 6.20–17.71 | 18.35–52.43 |
| Claude Sonnet 5.6 | 3.73–10.65 | 12.40–35.42 | 36.70–104.87 |
| Muse Ember 1.1 at high effort, $0.07 / $0.35 [S] | 0.35 | 1.09 | 3.19 |

- **Muse Ember** is on Meta's price page in Standard mode, so it isn't the `-contributor` tier. Tried on 30 Dec 2026: [what came out](ai-models.md#muse-ember-tried-as-a-cheaper-model). It can be chosen on the admin page.
- **Apple's own models** on its servers have no API cost for small developers [S], but they run from the app, not from our backend. Not looked into.

## Fixed costs

| | Per month | |
|-|-----------|-|
| Server, 4 GB memory, up to 100 households | €6.94 without VAT | netcup, 12-month contract [S]; which size is enough [A] |
| Server, 8 GB, up to 1,000 | €12.18 | the same |
| Two servers, 32 GB each, up to 10,000 | €76.24 | the same. We have one server today ([0012](decisions/0012-one-server-installed-by-a-script.md)) |
| Backups and photos | €0, copied to our Mac; above 100 households 0.2 GB each [A] at $0.0185 per GB | Cloudflare R2, price from 1 Jan 2027 [S], as an example |
| Domain | $1.18 ($14.20 a year) | a `.app` name [S] |
| Apple Developer Program | $8.25 ($99 a year) | [S] |

| Paying households | 1 | 10 | 100 | 1,000 | 10,000 |
|-------------------|---|----|-----|-------|--------|
| Fixed costs, lei per month with VAT | 102.20 | 102.20 | 102.20 | 158.61 | 775.37 |
| Per household | 102.20 | 10.22 | 1.02 | 0.16 | 0.08 |
| Left in all at the recommended price | −92 | −5 | 874 | 9,603 | 96,838 |

- **11 paying households cover the fixed costs** (cheaper price: 31, dearer: 7). All normal, half paying yearly.
- **Not included:** bookkeeping, company costs, support, advertising. Every 100 lei a month of those needs about 10 more households.

## What comes off the price

| Of 29.99 lei a month | lei |
|----------------------|-----|
| VAT, 21% in Romania [S] | 5.20 |
| Apple, 15% of the price without VAT [S] | 3.72 |
| **Reaches us** | **21.07** (70%) |

- **Apple's commission in the EU:** 26% since 1 Oct 2026; **15% in the Small Business Program** [S]. That is for new developers and those with up to $1 million a year in proceeds, and you have to enrol. Without it, 7.45 lei is left instead of 9.76.
- **VAT:** Apple's agreement lists Romania and the other EU countries among those where Apple collects the tax and pays it on [S]. The commission is counted on the price without it.
- **Own payment instead of Apple's:** Apple then takes 10% [S], and VAT and a monthly report are ours. That saves 1.05 lei per household before the payment company's fee. Not worth it now, and the choice binds for 12 months.
- **Currency:** we pay for AI in dollars and earn lei. A dollar 10% dearer costs 0.81 lei per normal household.
- **Other EU countries:** €5.99 leaves €4.35 at 17% VAT (Luxembourg) and €4.01 at 27% (Hungary). One euro price is fine.

## Similar apps

Purchases listed on the Romanian App Store, seen 30 Dec 2026 [S]. The store lists every product an app has, old prices and offers included, without saying which is on sale today or what it includes.

| App | Kind | Month, lei | Year, lei |
|-----|------|-----------|-----------|
| [Samsung Food](https://apps.apple.com/ro/app/id1133637674) | Recipes, plans | 39.99 | 299.99 |
| [ReciMe](https://apps.apple.com/ro/app/id1593779280) | Recipes, plans | 29.99 | 199.99 |
| [Flavorish](https://apps.apple.com/ro/app/id6478546136) | Recipes | 29.99 | 299.99 |
| [DishGen](https://apps.apple.com/ro/app/id6473455744) | AI recipes | 39.99 | 399.99 |
| [Pestle](https://apps.apple.com/ro/app/id1574776971) | Recipes | 14.99 | 129.99 |
| [Plan to Eat](https://apps.apple.com/ro/app/id1215348056) | Plans | not found | 299.99 |
| [Cookidoo](https://apps.apple.com/ro/app/id714004506) | Recipes for Thermomix | not found | 299.99 and 399.99 |
| [Smantry](https://apps.apple.com/ro/app/id1575424944) | Pantry, expiry | 14.99 | 129.99; family 234.99 |
| [AnyList](https://apps.apple.com/ro/app/id522167641) | Shopping list, recipes | not found | one person 49.99; **household 79.99** |
| [Bring!](https://apps.apple.com/ro/app/id580669177) | Shopping list | 8.99 | 49.99 |
| [MyFitnessPal](https://apps.apple.com/ro/app/id341232718) | Calories | 39.99 and 102.99 | 199.99 and 409.99 |
| [Lifesum](https://apps.apple.com/ro/app/id286906691) | Calories | 39.99 and 52.99 | 259.99 |
| [Cronometer](https://apps.apple.com/ro/app/id1145935738) | Calories | 41.99 and 59.99 | 209.99 and 299.99 |
| [Yazio](https://apps.apple.com/ro/app/id946099227) | Calories | not clear | 74.99 and 149.99 ("12 Months") |
| [Fitia](https://apps.apple.com/ro/app/id1448277011) | Calories | 44.99 to 50.99 | 146.99 to 162.99; **family 239.99** |

- Apps with recipes and plans ask 30 to 40 lei a month and 200 to 400 a year. Shopping lists cost much less.
- **Not found or not checked:** Mealime (not in the Romanian store's search results), prices inside the apps, Google Play, how many people a subscription covers except where the name says it, and what people in Romania would really pay.

## Break-even per kind of use

Price per month, with VAT:

| | Light | Normal | Heavy |
|-|-------|--------|-------|
| Covers the AI | 3.47 lei | 11.52 lei | 34.04 lei |
| Covers AI and fixed costs at 100 households | 4.93 | 12.97 | 35.50 |
| Keeps half of what Apple pays us | 6.95 | 23.03 | 68.08 |
| Left at the recommended price, monthly / yearly | 18.63 / 12.19 | 12.98 / 6.54 | −2.85 / −9.28 |

Light households pay for heavy ones. If three in ten were heavy and the rest normal, 5.01 lei would be left per household instead of 9.76.

## Per household or per person

| Normal household, paid monthly | Reaches us | Left after AI |
|--------------------------------|-----------|---------------|
| **One household price, 29.99 lei** | 21.07 | 12.98 |
| 14.99 lei per person, both adults pay | 21.06 | 12.97 |
| 14.99 lei per person, only one pays | 10.53 | 2.44 |

**Per household.** The plan, receipts and pantry are shared, so a second person adds little AI cost [A], and a price per person punishes inviting the family. One person pays; our backend opens it for the household.

## Trial, free use and a fair limit

| | Costs us | Per household that then pays |
|-|----------|------------------------------|
| **14 days of everything, once** (half a normal month [A]) | 4.04 lei | 11.56 lei, once, if 35% stay [A] |
| Free tier with a little AI: 2 recipes, 4 food texts, 1 receipt a month [A] | 0.50 lei a month | 23.31 lei **every month**, if 2.1% pay [S] and the others stay |
| Free without AI: list, pantry by hand, own recipes | almost nothing; disk only | |

- **So: a trial, not a free tier with AI.** One paying household can't carry about 47 free ones.
- The 35% lies between two medians from RevenueCat [S]: 25.5% for trials under 4 days, 42.5% for 17 to 32 days.
- **Yearly price:** 31% off twelve months. We get the money at once, but have a year of AI ahead. RevenueCat reports that about 72% of yearly subscribers turn off renewal in the first year [S].

**Limit per household and month** [A], about four to ten times normal use, regenerations included:

| | Limit | Normal | Heavy |
|-|-------|--------|-------|
| Recipes of every kind (new, changed, variant, separate dish, another one) | 100 | 21 | 78 |
| Week plans (one part counts as a third) | 20 | 5.3 | 14.7 |
| Food texts | 200 | 20 | 60 |
| Receipts | 40 | 8 | 16 |
| Labels | 60 | 8 | 30 |
| Nutrition | 20 | 4 | 8 |

| One household, lei per month | Costs | Left, paid monthly / yearly |
|------------------------------|-------|------------------------------|
| Heavy | 23.91 | −2.85 / −9.28 |
| Exactly at the limit: about the most one can lose us | 39.24 | −18.17 / −24.61 |
| No limit: 10 recipes, 10 texts and a week plan every day | 59.57 | −38.50 / −44.93 |
| No limit: a script asking for plans one after another, all month | 17,992 | −17,971 / −17,978 |

- **A limit is needed before anyone outside pays or tries it**, because of the last row, not because of keen cooks.
- Over the limit: say so kindly and when it opens again; or go on with a cheaper model.

## For an accountant

- Which form we sell through (person or company), and the income tax. None of it is in these numbers.
- How Apple's payments are invoiced and declared, when Apple Distribution International in Ireland collects the VAT.
- VAT on bills from abroad (AI, server, Apple's yearly fee): do we owe it here, do we need to register for that, and can we get it back? Without the 21% on our costs, 1.40 lei more is left per household.
- When we'd have to register for VAT ourselves, and whether sales through Apple count towards it.

## Not checked

- The AI provider's real bill: the measured cost is our own count of tokens. One plan stopped at 120 s, and we don't know if it was charged.
- Receipts and labels, which are 16% of a normal month. Long lists of foods. Real households.
- Google Play's commission, for Android later. Refunds and failed payments.
- Whether App Store Connect has these exact prices in lei. Other apps show the lei ones.
- Whether App Review accepts one payer opening the app for a household that isn't an Apple family.
- Hetzner: its page showed no prices and "currently unavailable" for the small servers, so we used netcup.

## Sources

All seen 30 Dec 2026, unless a date says otherwise.

- **Apple:** [EU terms](https://developer.apple.com/support/apps-in-the-eu/), [Small Business Program](https://developer.apple.com/app-store/small-business-program/) (also Apple's models without API cost), [license agreement](https://developer.apple.com/support/terms/apple-developer-program-license-agreement/), Schedule 2 sections 3.2 and 3.4 and Exhibit B (web version; the PDF is the binding one), [subscriptions](https://developer.apple.com/app-store/subscriptions/), [yearly fee](https://developer.apple.com/programs/enroll/), [Romania's VAT](https://developer.apple.com/news/?id=yo2104n5)
- **VAT rates:** [Your Europe](https://europa.eu/youreurope/business/taxation/vat/vat-rules-rates/indexamp_ro.htm)
- **Exchange rates:** [ECB](https://www.ecb.europa.eu/stats/eurofxref/eurofxref-daily.xml), 29 Dec 2026: €1 = 5.3496 lei = $1.0662
- **AI prices:** [Meta](https://dev.meta.ai/docs/pricing-rate-limits); the others from [ai-models.md](ai-models.md#other-providers), 27 Dec 2026
- **Server, storage, domain:** [netcup](https://www.netcup.com/en/server/vps) (prices there include 19% VAT), [Cloudflare R2](https://developers.cloudflare.com/r2/pricing/), [.app names](https://porkbun.com/about/domain-cost-calculator/app) (a seller's comparison, not the registry)
- **How many pay:** [RevenueCat, 2026](https://www.revenuecat.com/blog/growth/subscription-app-trends-benchmarks-2026): all kinds of apps, not food apps or Romania
