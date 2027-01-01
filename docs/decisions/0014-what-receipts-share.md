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
| Shop | A chain from our own list (`private.known_chain`), as we spell it, and its country | Branch; every other shop: its name can be a person's |
| Price | Product, chain, price, pack, loyalty card, the **Monday of its week** | Day, time, total, which receipt |
| Name | What a text means at such a chain, as **most households** say; the newest when they are even. Its pack size as read | What each household said; a pack size somebody typed, also when their next reading brings it back |
| Product | A new food, if the name is as the AI read it and is short and plain, and it has no allergen that wasn't read: nobody can correct it for everyone yet | One somebody typed, and what isn't food: a pregnancy test is nobody's business |
| Photo | | **We don't keep it.** It goes to the AI without its metadata. The AI company may keep it for a limited time ([how long](../ai-models.md)), so the app says so, and declares photos in its privacy manifest |

- **Only what was read:** a price needs the chain, day, quantity, pack and amounts of the reading. Each line of it counts once, and a reading for one receipt.
- **One price a week** per household, product and chain. So a receipt saved twice, or deleted and saved again, counts once.
- **Absurd prices** under 0.05 or over 5,000 per kg, litre or piece aren't shared. Those over 5 times what others paid in the middle, or under a fifth of it, are left out when prices are read, once there are three.
- **Allergies are strict.** When the receipt names an allergen the product doesn't have, in its text or as the AI wrote it out, the match is no vote for everyone, and an earlier vote for it goes. In the household the line is marked to check, and the food keeps the allergen.
- **The photo:** the docs only said it stays private. It can show card digits and names, and nothing of ours needs it after the reading.
- **Demo households** share nothing.

## Consequences

- **A price can still give something away while few use the app:** with two households, a price that isn't yours is the other's. It says a product, a chain and a week. Before the app opens to strangers, look again at option 3.
- **New products can be seen as they appear:** who keeps looking at the catalogue sees that somebody just bought a food nobody had before, though not who or where.
- **One household decides what a text means while no other has said,** and with two the newest answer counts. From three on, one can't change what the others agree on.
- **A chain we don't list** has no shared prices or names until we add it.
- **A food a household typed itself** ("Lapte") has shared prices only once everyone has a product of that name.
- No comparison of branches of one chain, and no price of a certain day.
- A deleted receipt leaves its prices in the pool. The privacy notice must say so.
- Nobody can look at the photo again; a receipt that was read badly has to be scanned again.
- Whoever operates the server can still see which household gave a price that week (`private.price_given`, no more than its receipts say). No endpoint reads it.
