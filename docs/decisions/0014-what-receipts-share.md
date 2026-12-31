# 0014: What a receipt shares, and what stays at home

- **Status:** accepted
- **Date:** 2026-12-31

## Context

Prices are pooled without saying whose they are ([0005](0005-pooled-price-data.md)). Now receipts really feed the pool. With few households in it, a shop's branch, the day and the other rows of the same receipt can say whose a price is. And one household could spoil prices or names for everyone. What has gone into the pool can't be taken out again, as nothing says whose it was.

## Options considered

1. Share shop with branch, day and price, as first planned.
2. Share chain, week and price.
3. Share nothing until enough households have the same product. Safest, but with few households nobody would see any price.

## Decision

Option 2.

| | Everyone gets | Stays with the household |
|-|---------------|--------------------------|
| Shop | Chain and country, once read on a receipt | Branch; a chain somebody typed |
| Price | Product, chain, price, pack, loyalty card, the **Monday of its week** | Day, time, total, which receipt |
| Name | What a text means at a chain, as **most households** say; the newest when they are even | What each household said |
| Product | A new one, if the name is as the AI read it and is short and plain | One somebody typed |
| Photo | | **Nobody keeps it.** It goes to the AI, without its metadata, and isn't stored |

- **One price a week** per household, product and chain. So a receipt saved twice, or deleted and saved again, counts once.
- **Absurd prices** under 0.05 or over 5,000 per kg, litre or piece aren't shared. Those far from what others paid are left out when prices are read.
- **Allergies are strict.** A text that names an allergen the product doesn't have is never matched for everyone. In the household the line is marked to check, and the food keeps the allergen.
- **The photo:** the docs only said it stays private. It can show card digits and names, and nothing needs it after the reading.
- **Demo households** share nothing.

## Consequences

- **A price can still give something away while few use the app:** with two households, a price that isn't yours is the other's. It says a product, a chain and a week. Before the app opens to strangers, look again at option 3.
- **A food a household typed itself** ("Lapte") has shared prices only once everyone has a product of that name.
- No comparison of branches of one chain, and no price of a certain day.
- A deleted receipt leaves its prices in the pool. The privacy notice must say so.
- Nobody can look at the photo again; a receipt that was read badly has to be scanned again.
- Whoever operates the server can still see which household gave a price that week (`private.price_given`, no more than its receipts say). No endpoint reads it.
