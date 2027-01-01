# Scanning and spending screens

_Approved by the user 2026-10-28. Stories: [#16](https://github.com/traista-eugen/merinde/issues/16)–[#20](https://github.com/traista-eugen/merinde/issues/20), [#34](https://github.com/traista-eugen/merinde/issues/34), [#40](https://github.com/traista-eugen/merinde/issues/40), [#41](https://github.com/traista-eugen/merinde/issues/41). Build days: 2–3 Nov. AI states follow [design-system.md](design-system.md#ai-action-states)._

Cameras are the system ones; we only design what comes after them. Photos are sent as JPEG (the API takes no HEIC).

| Scan | Camera | Opens from |
|------|--------|-----------|
| Receipt | `VNDocumentCameraViewController` (edge detection, auto-capture, retake) | List → Done shopping, Spending `+`, Pantry → Update pantry |
| Barcode | `DataScannerViewController`, EAN-13 / EAN-8, highlights the code | Pantry → Update pantry |
| Expiry date | `DataScannerViewController` text mode, tap the date, then a photo goes to `label-read` | Pantry item, Review changes row |

## Scan a receipt (sheet, large)

One sheet from the photos to Save.

- **Before the first scan,** once per person: "Your prices help everyone, without your name" says what is shared ([0014](../decisions/0014-what-receipts-share.md)). Also in the Household sheet, as "How prices are shared".
- **Camera** opens at once. Up to 4 photos are read as soon as it is done; more have to be removed first. **Choose photos** is for the photo library, and the only way where there is no camera. Several chosen photos show first with their order: "From top to bottom?"
- **Hint:** a long receipt in 2 to 4 photos that overlap a little. The camera refused: say so, with Open Settings.
- **The photos** are only in memory, and go once the receipt is read or somebody throws them away. "Take new photos" keeps the old ones until there are new ones.
- **Closing loses nothing:** a reading goes on, and a toast says when it is ready. Photos that weren't read wait at the top of Spending while the app is open. What was read waits on the phone, under "Not saved yet", until it is saved or thrown away. When the phone has no room to keep it, the app says to leave it open.
- **The sheet closes by itself** when the receipt on it is saved or thrown away. It never turns into the camera.

## Review receipt (same sheet)

| | |
|-|-|
| Working | Receipt thumbnail, skeleton header and lines, "Reading the receipt…". The lines come all at once, already matched, so there is no "Matching 23 lines…". Stop keeps the photos |
| Header | Shop chain and branch ("Lidl · Calea Moșilor"), date and time, total (Figures). Tap to correct any of them |
| Check these | Saffron section with lines the AI wasn't sure of: raw text in monospace ("GARL 250G"), the guess ("Garlic?"), then That's right, Something else (→ Fix match) and Amounts (→ Line). It can be saved with some left |
| Already added from the list | Herb section, collapsed: lines matched to items ticked on the list around that day. A line that wasn't has "This is that one" with what was ticked around that day; two lines can be the same one (2 l ticked, bought as 2 × 1 l). "It isn't that one" holds: nothing links it again. Prices are recorded; the pantry isn't added to twice ([#14](https://github.com/traista-eugen/merinde/issues/14), [how](../architecture.md#ticked-food-in-the-pantry)) |
| Matched | Raw text small, product name, quantity, line price. Toggle per line "Add to pantry"; non-food (bags, detergent) defaults off and says "Spending only". What was ticked has no toggle and always goes along, so the food gets its amount and the allergens on the receipt |
| Discounts ([#41](https://github.com/traista-eugen/merinde/issues/41)) | Discount lines ("REDUCERE", Lidl Plus, Kaufland Card) attach to their item: regular price struck through, price paid in semibold, a Herb tag "Lidl Plus −3,00". The header adds "saved 12,30". Spending uses the price paid; price observations keep both prices and whether a loyalty card was needed |
| Line (pushed) | Tap a line: product, quantity, pack, paid, discount, loyalty card, pantry, "This is that one", and Leave this line out. An amount that can't be read is never replaced by the last one that could: the line says "An amount is missing", and the receipt can't be saved until it is there |
| Doesn't add up | "4,29 RON more than the lines": a line is missing, or a discount for the whole receipt. It can be saved all the same. Add a line is there too |
| Old date | "27 Oct 2024. Is the year right?" when it's more than a year ago, or still to come. After the date is corrected, what was ticked around the new one is asked again |
| Saved already | "This looks like the receipt Ioana saved on 27 Oct." See it / It's another one / Throw this away |
| Allergen | "The receipt says peanuts" on a line whose product doesn't, under Check these, and again after Fix match. The food keeps them, and the [pantry item](pantry-plan-list.md#item-pushed) shows them. A new product is made with them, so it asks nothing. Save asks once more while one of them hasn't been looked at |
| Pack size ([#40](https://github.com/traista-eugen/merinde/issues/40)) | When the line and product data don't give a pack size, the line asks inline ("Pack size? 200 g · 400 g · other") so a unit price can be stored |
| Footer | "Merinde never saves card numbers, loyalty numbers or names." |
| Action | "Save receipt" → toast "Saved · 187,40 RON at Lidl" |
| Failed | "Couldn't read this receipt." Take new photos / Try again. If it's not a receipt: "This doesn't look like a receipt." Take new photos |
| No internet | Reading needs it. Saving doesn't: the receipt waits on the phone and is sent by itself, once. Looking at it changes nothing; "Change it" takes it back to check. After it was sent without an answer it can't be changed, as it may be saved, and throwing it away says what goes and what stays. Signing out asks first, and says how many aren't saved |
| Can't be saved | It stays, and says why: a product that isn't there any more has to be chosen again; anything else asks to check the date, the shop and the amounts. Only one that somebody has deleted meanwhile goes, with a toast |

## Receipt (pushed from Spending)

The saved receipt, read only: total, who saved it, the lines with their unit price and "Went to the pantry" or "In the pantry since you ticked it". Delete asks: keep the food, or delete what is left of it too. What was ticked on the list and the shared prices always stay.

## Fix match (pushed in the sheet)

- Raw line on top ("GARL 250G · 4,99 RON"), search field prefilled with the guess.
- Results from the shared catalogue, each with "The receipt says peanuts" when it would hide an allergen; last row "New product “…”". Without internet only that one.
- Footnote: "You'll see this name from now on. If Merinde knows the shop and you pick a product it found, others there see it too once most say so." One vote for everyone's, and none when the product lacks an allergen the receipt names ([0014](../decisions/0014-what-receipts-share.md)).

## Barcode result (sheet, medium)

| | |
|-|-|
| Found | Product name (Title serif), brand, package size; nutrition per 100 g as a two-column table (energy, fat, carbohydrates, sugars, protein, salt); source "Open Food Facts" |
| Actions | "Add to pantry" (`.borderedProminent`) → quantity 1, estimated expiry, then "Read date from label" offer |
| Unknown | "We don't know this product yet." Name field, category picker, "Save and add" (saved to the shared catalogue, [#17](https://github.com/traista-eugen/merinde/issues/17)) |
| Working | Inline spinner under the code, "Looking up 5941234567890…" |

## Expiry date confirm (sheet, medium)

- Crop of the photo with the date highlighted, the read date large ("14 Nov 2026"), and what it replaces ("Was ~31 Oct, estimated").
- "Use this date" (`.borderedProminent`), Retake. Dates in the past ask "This date has passed. Use it anyway?"
- Formats: DD.MM.YYYY, DD/MM/YY, "expiră la", "a se consuma de preferință înainte de" ([#18](https://github.com/traista-eugen/merinde/issues/18)).

## Spending (tab root)

| | |
|-|-|
| Title | "Spending", large serif |
| Toolbar | Household button, `+` → receipt camera |
| Period | Segmented `Picker`: Week, Month |
| Total | Big figure (Display serif, Figures) "1.284,00 RON", "This month", change vs the previous period until the same day ("8% more than last month by now"). Nothing was spent by then: no comparison. RON and EUR are never added up: each has its own total, chart and shops, one after the other |
| Chart | Swift Charts `BarMark`, last 6 weeks or months, the one that shows in accent, others in `BarFill`. Tapping a bar shows its total and shops |
| By shop | Rows: shop, total, share bar; "Unknown shop" when the receipt named none ([#19](https://github.com/traista-eugen/merinde/issues/19)) |
| Food waste card | Beet-tinted: "46 RON thrown away", "7 items this month · most often yogurt" → Food waste ([#34](https://github.com/traista-eugen/merinde/issues/34)) |
| Price changes | Products whose price changed since you last bought them: "Sour cream 20%", "↑ +11%, 37,45 → 41,45 RON/kg, Lidl" in Beet, or a Herb down-arrow ([#20](https://github.com/traista-eugen/merinde/issues/20)). Per kg, litre or piece and before discounts, as packs differ. Tap → Product |
| Receipts | Latest receipts; tap → Receipt (read-only review screen) |
| Couldn't load | The receipts stay; "Couldn't load the spending", Try again. After a refresh that failed the last sums stay, and a line says so |
| Empty | `ContentUnavailableView`: "No receipts yet", "Scan one after shopping to see where the money goes.", Scan receipt |

Not built yet: the food waste card.

## Product (pushed)

Opens from a price change or receipt line in Spending, from a pantry item ("Prices"), and from a list item's long press, there as a sheet.

| | |
|-|-|
| Header | Title "Prices"; product name (Display serif), "Compared per kilo, any pack size" ([#40](https://github.com/traista-eugen/merinde/issues/40)) |
| Cheapest card | Herb-tinted: "Cheapest now", "Kaufland", "34,75 RON/kg" (its pack is under Latest prices) |
| Since last purchase | "Since you last bought it", "Lidl", "↑ 4,00 RON (+11%)": Beet when the price rose, Herb when it fell, no card when it is the same |
| Chart | Swift Charts `LineMark` per shop over 3 months, unit price per kg / litre / piece, from pooled observations; legend under the chart. At most 4 shops, the cheapest first, each with its own colour, dashes and symbol; the others are only in the list. The axis doesn't start at zero, as prices differ by little. A finger on the chart shows that week's prices. Hidden while every shop has one week only |
| Latest prices | Row per shop: unit price, with pack, shelf price and week seen ("200 g · 8,29 · week of 2 Nov"), "With a loyalty card", and "Seen long ago, may have changed" for one that doesn't count any more |
| No prices | "No prices yet", "They come from receipts. Scan one after shopping, and Merinde compares the shops here." |
| Footnote | "From receipts scanned by Merinde households. A price with a loyalty card says so." |

## Food waste (pushed)

From the Spending card ([#34](https://github.com/traista-eugen/merinde/issues/34)).

| | |
|-|-|
| Period | Segmented Week / Month |
| Total | "46 RON" in Beet, Display serif; "thrown away in October · 7 items"; change vs the previous period (Herb when lower) |
| Chart | `BarMark` per week, current week in Beet |
| Most wasted | Rows: product, times thrown away, value ("Yogurt · 3× · 10,47 RON"); `~` for estimated values |
| Counts | Items marked thrown away, and items that expired unused (asked about on the Use soon screen) |
| Footnote | "Values come from your receipts; ~ means estimated." |

