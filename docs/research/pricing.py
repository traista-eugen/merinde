#!/usr/bin/env python3
"""What a Merinde subscription should cost. Research, not a decision.

Run:  python3 docs/research/pricing.py
Change anything in "Assumptions" and run it again. Every calculated number in
docs/pricing.md comes from this output. No dependencies.

Marks: [M] measured on 30 Dec 2026 with Muse Spark 1.3 (a few requests each) and Muse Ember 1.1,
       [E] estimate from docs/ai-models.md, never measured,
       [S] from an official page or a store page (links in docs/pricing.md),
       [A] assumed by us; nobody has checked it with real households.
"""

# ---------------------------------------------------------------- Assumptions

# Exchange rates, European Central Bank, 29 Dec 2026 [S]
USD_PER_EUR = 1.0662
RON_PER_EUR = 5.3496

# USD per 1M tokens, in and out [S]. Only Spark and Ember were measured with our prompts.
MAIN = "Muse Spark 1.3"
MODELS = {
    MAIN: (1.25, 4.25),
    "Claude Haiku 5.5": (0.10, 0.50),
    "GPT-6 Luna": (0.10, 0.50),
    "Gemini 3.1 Flash-Lite": (0.25, 1.50),
    "Gemini 3.5 Flash-Lite": (0.30, 2.50),
    "GPT-6.1 Terra": (1.00, 5.00),
    "Claude Sonnet 5.6": (2.00, 10.00),
    "Muse Ember 1.1": (0.07, 0.35),  # at high effort; not in our catalogue
}
OTHER_TOKENS = (0.7, 2.0)  # [A] the others, except Ember, need 0.7 to 2 times Spark's tokens

PLAN_PARTS = 3  # [A] a week asked for in 3 parts: the input 3 times

# Tokens in and out for one action
TOKENS = {
    "recipe": ((1601 + 1786 + 1530 + 1592) / 4, (2127 + 3071 + 3496 + 3994) / 4),  # [M]
    "edit": (2159, 2956),  # [M]
    "variant": ((2453 + 2617) / 2, (2416 + 3423) / 2),  # [M]
    "week plan": ((4423 + 3942) / 2 * PLAN_PARTS, (14930 + 16820) / 2),  # [M], parts [A]
    "separate dish": (3718 + (2453 + 2617) / 2, 4295 + (2416 + 3423) / 2),  # [M]
    "food text": ((1254 + 1337) / 2, (234 + 1781) / 2),  # [M], middle of the range
    "receipt": (6000, 3000),  # [E]
    "label": (2000, 400),  # [E]
    "nutrition": ((1028 + 1061) / 2, (4320 + 4926) / 2),  # [M], about 14 foods
}

# The same for models measured apart from Spark
OWN_TOKENS = {
    "Muse Ember 1.1": {  # at high effort, 30 Dec 2026
        "recipe": (1723, 5480), "edit": (2136, 1881), "variant": (2227, 2808),  # [M]
        "week plan": (5300 * PLAN_PARTS, 13000 * PLAN_PARTS),  # [M]: a part of 4 to 6 meals takes that much; a week at once 22,000
        "separate dish": (6600 + 2227, 8700 + 2808),  # [M], tried twice
        "food text": (1346, 2054), "nutrition": (1061, 4540),  # [M]
        "receipt": (6000, 6000), "label": (2000, 800),  # [A] twice the output of Spark's estimate
    },
}

# Actions per household and month [A]. A week plan is 14 meals.
WEEKS = 52 / 12
USE = {
    #                 light  normal       heavy
    "week plan":      (2,    WEEKS,       2 * WEEKS),
    "recipe":         (2,    6,           20),
    "edit":           (1,    6,           20),
    "variant":        (1,    3,           10),
    "separate dish":  (0,    2,           8),
    "food text":      (8,    20,          60),
    "receipt":        (3,    8,           16),
    "label":          (2,    8,           30),
    "nutrition":      (1,    4,           8),
}
KINDS = ("light", "normal", "heavy")
# "Make me another one": (recipes, week plans) per month [A]
AGAIN = {"none": (0, 0), "a few": (4, 1), "many": (20, 6)}
AGAIN_FOR = {"light": "none", "normal": "a few", "heavy": "many"}

FAILED = 0.10  # [A] failed, repeated and stopped requests that are charged anyway

# Limit per household and month that normal use never meets [A].
# Regenerations count; "recipe" covers new, changed, variant and separate dish.
LIMIT = {"recipe": 100, "week plan": 20, "food text": 200, "receipt": 40,
         "label": 60, "nutrition": 20}

# What comes off the price
VAT = 0.21  # Romania [S]. Apple collects it and pays it on
COMMISSION = 0.15  # Small Business Program [S], on the price without VAT
COMMISSION_FULL = 0.26  # in the EU without the program, first year [S]
VAT_ON_COSTS = 0.21  # [A] VAT on our own bills that we can't get back

# Prices in lei and euro, with VAT: (month, year)
PRICES = {
    "cheaper": ((19.99, 149.99), (3.99, 29.99)),
    "recommended": ((29.99, 249.99), (5.99, 49.99)),
    "dearer": ((39.99, 349.99), (7.99, 69.99)),
}
KEEP = 0.50  # [A] a sensible margin: keep half of what Apple pays us
YEARLY_SHARE = 0.50  # [A] half of the households pay for a year

# Fixed costs, without VAT
APPLE_USD_YEAR = 99  # [S]
DOMAIN_USD_YEAR = 14.20  # [S] renewal of a .app name
# Server in EUR per month for up to n paying households: netcup's 12-month
# prices [S] without their 19% VAT; which size is enough is [A]
SERVERS = ((100, 8.26 / 1.19), (1_000, 14.50 / 1.19), (10_000, 2 * 45.36 / 1.19))
STORAGE_USD_GB = 0.0185  # [S] Cloudflare R2 from 1 Jan 2027, as an example
STORAGE_GB = 0.2  # [A] photos and a second copy of the backups, per household
STORAGE_FREE_BELOW = 100  # [A] up to here the backups go to our own Mac
HOUSEHOLDS = (1, 10, 100, 1_000, 10_000)

# Trial and free use
TRIAL_SHARE = 0.5  # [A] 14 days: half of a normal month
TRIAL_PAID = 0.35  # [A] between the 25.5% and 42.5% medians in the sources
FREE_PAID = 0.021  # [S] median for apps with a free version, by day 35
FREE_TASTE = {"recipe": 2, "food text": 4, "receipt": 1}  # [A] a free tier with some AI

# One household without any limit, all month [A]
EXTREME = {"recipe": 10 * 30, "week plan": 30, "food text": 10 * 30}
PLAN_SECONDS = 80  # [M] 60 to 100 s for 14 meals; a script asking all day long

# ---------------------------------------------------------------- Calculation


def action(name, model=MAIN, tokens=1.0):
    """USD for one action, without failures or VAT."""
    price, used = MODELS[model], OWN_TOKENS.get(model, TOKENS)[name]
    return (used[0] * price[0] + used[1] * price[1]) / 1e6 * tokens


def bundle(counts, model=MAIN, tokens=1.0):
    """USD for some actions, with what failed."""
    return sum(n * action(a, model, tokens) for a, n in counts.items()) * (1 + FAILED)


def month(kind, again=None, model=MAIN, tokens=1.0):
    """USD for a household's month, without VAT."""
    counts = {a: n[KINDS.index(kind)] for a, n in USE.items()}
    recipes, plans = AGAIN[again or AGAIN_FOR[kind]]
    counts["recipe"] += recipes
    counts["week plan"] += plans
    return bundle(counts, model, tokens)


def ron(usd):
    """Our cost in lei, with the VAT we can't get back."""
    return usd / USD_PER_EUR * RON_PER_EUR * (1 + VAT_ON_COSTS)


def eur(lei):
    return lei / RON_PER_EUR


def net(price, vat=VAT, commission=COMMISSION):
    """What reaches us from a price with VAT."""
    return price / (1 + vat) * (1 - commission)


def gross(needed):
    """The price with VAT that leaves this much."""
    return needed / (1 - COMMISSION) * (1 + VAT)


def fixed(households):
    """Fixed costs per month in lei, for all households together."""
    server = next(price for limit, price in SERVERS if households <= limit)
    usd = (APPLE_USD_YEAR + DOMAIN_USD_YEAR) / 12
    if households > STORAGE_FREE_BELOW:
        usd += STORAGE_USD_GB * STORAGE_GB * households
    return ron(usd + server * USD_PER_EUR)


def paid(name, yearly=None):
    """Lei per month that reach us; both kinds of payer together without `yearly`."""
    monthly, year = PRICES[name][0]
    both = net(monthly), net(year / 12)
    if yearly is None:
        return both[0] * (1 - YEARLY_SHARE) + both[1] * YEARLY_SHARE
    return both[1] if yearly else both[0]


# --------------------------------------------------------------------- Tables


def table(title, head, rows):
    print(f"\n## {title}\n")
    print("| " + " | ".join(head) + " |")
    print("|" + "---|" * len(head))
    for row in rows:
        print("| " + " | ".join(str(cell) for cell in row) + " |")


def lei(value):
    return f"{value:.2f}"


def main():
    print(f"USD 1 = {RON_PER_EUR / USD_PER_EUR:.2f} lei. "
          f"Our costs include {VAT_ON_COSTS:.0%} VAT unless it says 'tokens only'.")

    table("One action, tokens only", ["Action", "In", "Out", "USD", "bani"],
          [(a, round(t[0]), round(t[1]), f"{action(a):.4f}",
            f"{action(a) / USD_PER_EUR * RON_PER_EUR * 100:.0f}") for a, t in TOKENS.items()])

    table("Uses per month", ["Action", *KINDS],
          [(a, *(f"{n:.1f}".removesuffix(".0") for n in counts)) for a, counts in USE.items()]
          + [("again: recipes / week plans", *("%d / %d" % AGAIN[AGAIN_FOR[k]] for k in KINDS))])

    table("AI cost per household and month", ["Kind", "Tokens only, USD", "lei with VAT", "EUR with VAT"],
          [(k, f"{month(k):.2f}", lei(ron(month(k))), lei(eur(ron(month(k))))) for k in KINDS])

    total = month("normal")
    counts = {a: n[1] for a, n in USE.items()}
    parts = {a: bundle({a: n}) for a, n in counts.items()}
    recipes, plans = AGAIN["a few"]
    parts["regenerations"] = bundle({"recipe": recipes, "week plan": plans})
    table("Where a normal month goes", ["Action", "lei", "Share"],
          [(a, lei(ron(c)), f"{c / total:.0%}") for a, c in sorted(parts.items(), key=lambda x: -x[1])])

    table("Regenerations, normal use", ["How many", "recipes / plans", "lei per month"],
          [(g, "%d / %d" % n, lei(ron(month("normal", g)))) for g, n in AGAIN.items()])
    table("One more regeneration", ["Of", "lei"],
          [("a recipe", lei(ron(bundle({"recipe": 1})))),
           ("a week's plan", lei(ron(bundle({"week plan": 1})))),
           (f"one of its {PLAN_PARTS} parts", lei(ron(bundle({"week plan": 1 / PLAN_PARTS}))))])

    rows = []
    for model in MODELS:
        low, high = (1, 1) if model == MAIN or model in OWN_TOKENS else OTHER_TOKENS
        cells = []
        for kind in KINDS:
            a, b = ron(month(kind, model=model, tokens=low)), ron(month(kind, model=model, tokens=high))
            cells.append(lei(a) if a == b else f"{lei(a)} to {lei(b)}")
        rows.append((model, *cells))
    table("Other models, lei per month (tokens NOT measured except the Muse models)", ["Model", *KINDS], rows)

    table("Fixed costs", ["Paying households", "lei per month", "per household", "EUR per household"],
          [(f"{n:,}", lei(fixed(n)), lei(fixed(n) / n), lei(eur(fixed(n) / n))) for n in HOUSEHOLDS])

    rows = []
    for name, (in_lei, in_eur) in PRICES.items():
        for period, i in (("month", 0), ("year", 1)):
            price, divide = in_lei[i], (1, 12)[i]
            before_vat = price / (1 + VAT)
            rows.append((name, period, lei(price), lei(price - before_vat), lei(before_vat * COMMISSION),
                         lei(net(price)), lei(net(price) / divide), lei(in_eur[i]),
                         lei(net(in_eur[i]) / divide),
                         f"{1 - in_lei[1] / 12 / in_lei[0]:.0%}" if i else ""))
    table("What is left of a price (lei; the last three in EUR)",
          ["Price", "Per", "lei", "VAT", "Apple", "Left", "Left per month", "EUR", "Left per month", "Yearly discount"],
          rows)

    rows = []
    for name in PRICES:
        for yearly in (False, True):
            left = paid(name, yearly)
            rows.append((name, "year" if yearly else "month", lei(left),
                         *(f"{lei(left - ron(month(k)))} ({(left - ron(month(k))) / left:.0%})" for k in KINDS)))
    table("Left after AI, lei per month", ["Price", "Paid per", "From Apple", *KINDS], rows)

    table("Break-even price per month, lei with VAT",
          ["Kind", "AI only", "with fixed costs at 100", f"keeping {KEEP:.0%}"],
          [(k, lei(gross(ron(month(k)))), lei(gross(ron(month(k)) + fixed(100) / 100)),
            lei(gross(ron(month(k)) / (1 - KEEP)))) for k in KINDS])

    rows = []
    for name in PRICES:
        margin = paid(name) - ron(month("normal"))
        need = next((n for n in range(1, 10_001) if n * margin >= fixed(n)), "never")
        rows.append((name, lei(margin), need, *(f"{n * margin - fixed(n):,.0f}" for n in HOUSEHOLDS),
                     f"{100 / margin:.1f}"))
    table(f"All households normal, {YEARLY_SHARE:.0%} pay yearly: lei per month in all",
          ["Price", "Left per household", "Households that cover the fixed costs",
           *(f"{n:,}" for n in HOUSEHOLDS), "Households per 100 lei of other costs"], rows)

    limit = ron(bundle(LIMIT))
    extreme = ron(bundle(EXTREME))
    script = ron(bundle({"week plan": 30 * 24 * 3600 / PLAN_SECONDS}))
    table("One very heavy household, lei per month",
          ["Case", "Costs", *(f"{name}, paid per {p}" for name in ("recommended",) for p in ("month", "year"))],
          [(case, f"{cost:,.2f}", f"{paid('recommended', False) - cost:,.2f}", f"{paid('recommended', True) - cost:,.2f}")
           for case, cost in (("heavy", ron(month("heavy"))), ("at the limit", limit),
                              ("no limit: 10 recipes, 10 texts and a week plan a day", extreme),
                              ("no limit: a script asking for plans all month", script))])
    normal_recipes = sum(USE[a][1] for a in ("recipe", "edit", "variant", "separate dish")) + recipes
    heavy_recipes = sum(USE[a][2] for a in ("recipe", "edit", "variant", "separate dish")) + AGAIN["many"][0]
    rows = [("recipe, all kinds", LIMIT["recipe"], normal_recipes, heavy_recipes),
            ("week plan", LIMIT["week plan"], f"{USE['week plan'][1] + plans:.1f}",
             f"{USE['week plan'][2] + AGAIN['many'][1]:.1f}")]
    rows += [(a, LIMIT[a], USE[a][1], USE[a][2]) for a in ("food text", "receipt", "label", "nutrition")]
    table("The limit next to the use, regenerations included", ["Action", "Limit", "Normal", "Heavy"], rows)

    trial = ron(month("normal") * TRIAL_SHARE)
    taste = ron(bundle(FREE_TASTE))
    table("Trial and free use, lei", ["What", "Per household", "Per household that then pays"],
          [("14 days of everything, once", lei(trial), lei(trial / TRIAL_PAID)),
           ("a free tier with a little AI, every month", lei(taste), lei(taste * (1 / FREE_PAID - 1)))])

    normal = ron(month("normal"))
    one, two = 14.99, 29.99
    table("Household or person, normal household, lei per month",
          ["Way", "From Apple", "Left after AI"],
          [(f"one household price, {two}", lei(net(two)), lei(net(two) - normal)),
           (f"{one} per person, both adults pay", lei(2 * net(one)), lei(2 * net(one) - normal)),
           (f"{one} per person, one pays", lei(net(one)), lei(net(one) - normal))])

    left = paid("recommended")
    base = left - normal
    cheap = ron(month("normal", model="Claude Haiku 5.5", tokens=OTHER_TOKENS[1]))
    year_price, month_price = PRICES["recommended"][0][1] / 12, PRICES["recommended"][0][0]
    blend = month_price * (1 - YEARLY_SHARE) + year_price * YEARLY_SHARE
    heavy_mix = 0.7 * normal + 0.3 * ron(month("heavy"))
    table("What moves the result: recommended price, normal use, lei per month left",
          ["Change", "Left", "Difference"],
          [(what, lei(value), f"{value - base:+.2f}") for what, value in (
              ("as assumed", base),
              ("no VAT on our costs", left - normal / (1 + VAT_ON_COSTS)),
              ("AI uses twice the tokens", left - 2 * normal),
              ("Haiku 5.5 with twice Spark's tokens", left - cheap),
              ("many regenerations", left - ron(month("normal", "many"))),
              ("three in ten households are heavy", left - heavy_mix),
              ("the dollar 10% dearer", left - 1.1 * normal),
              ("Apple's 26%, without the small business program", net(blend, commission=COMMISSION_FULL) - normal),
              ("Apple's 10%, own payment, before its fees", net(blend, commission=0.10) - normal),
              ("everyone pays yearly", paid("recommended", True) - normal),
              ("everyone pays monthly", paid("recommended", False) - normal))])

    euro = PRICES["recommended"][1]
    table("EUR price in other countries, left per month in EUR", ["VAT", "Monthly", "Yearly"],
          [(f"{rate:.0%}", lei(net(euro[0], rate)), lei(net(euro[1], rate) / 12)) for rate in (0.17, 0.19, 0.21, 0.27)])


if __name__ == "__main__":
    main()
