import {
  assert,
  assertEquals,
  assertRejects,
  assertStringIncludes,
} from "jsr:@std/assert@^1";
import {
  type AiDeps,
  AiError,
  type JsonSchema,
  schemaProblems,
} from "../mod.ts";
import { completion, memorySink, mockFetch } from "../testing.ts";
import {
  NON_ITEM_LINES,
  PRODUCT_LINES,
  UNPRICED_ONLY_LINES,
} from "./personal-data_cases.ts";
import {
  buildReceiptParseCall,
  type CandidateProduct,
  MAX_CANDIDATES,
  MAX_RECEIPT_PHOTOS,
  normaliseReceipt,
  RECEIPT_PARSE_SCHEMA,
  RECEIPT_PARSE_TASK,
  RECEIPT_UNITS,
  type ReceiptLine,
  type ReceiptModelOutput,
  type ReceiptParseInput,
  runReceiptParse,
} from "./receipt-parse.ts";

const TODAY = "2026-10-28";
const PHOTO = {
  type: "image" as const,
  base64: "/9j/4AAQSkZJRg",
  mimeType: "image/jpeg" as const,
};
const GARLIC: CandidateProduct = {
  id: "p-garlic",
  name: "Garlic",
  brand: null,
};
const SOUR_CREAM: CandidateProduct = {
  id: "p-cream",
  name: "Sour cream 20%",
  brand: "Napolact",
};
const INPUT: ReceiptParseInput = {
  locale: "ro",
  householdId: "hh-1",
  images: [PHOTO],
  candidates: [GARLIC, SOUR_CREAM],
  today: TODAY,
};

function line(overrides: Partial<ReceiptLine> = {}): ReceiptLine {
  return {
    raw_text: "GARL 250G 4,99 B",
    name: "Garlic",
    quantity: 1,
    unit: "pc",
    unit_price: 4.99,
    regular_price: 4.99,
    paid_price: 4.99,
    discount: null,
    discount_label: null,
    loyalty_card_needed: false,
    pack_size: { amount: 250, unit: "g" },
    is_food: true,
    product_id: "p-garlic",
    new_product_name: null,
    uncertain: false,
    ...overrides,
  };
}

function receipt(
  overrides: Partial<ReceiptModelOutput> = {},
): ReceiptModelOutput {
  return {
    is_receipt: true,
    shop: { chain: "Lidl", branch: "Calea Moșilor" },
    date: "2026-10-27",
    time: "18:42",
    currency: "RON",
    total: 10.28,
    lines: [
      line(),
      line({
        raw_text: "SMANTANA 20% 400G 8,29 A",
        name: "Sour cream",
        regular_price: 8.29,
        unit_price: 8.29,
        paid_price: 5.29,
        discount: 3,
        discount_label: "Lidl Plus",
        loyalty_card_needed: true,
        pack_size: { amount: 400, unit: "g" },
        product_id: "p-cream",
      }),
    ],
    ...overrides,
  };
}

function setup(...replies: Parameters<typeof mockFetch>[0]) {
  const mock = mockFetch(replies);
  const usage = memorySink();
  const deps: AiDeps = {
    fetch: mock.fetch,
    apiKey: "test-key",
    usageSink: usage.sink,
  };
  return { deps, requests: mock.requests, rows: usage.rows };
}

interface Body {
  model: string;
  messages: { role: string; content: string | Record<string, unknown>[] }[];
  response_format: { json_schema: { name: string; strict: boolean } };
  reasoning_effort?: string;
  max_tokens?: number;
}

function propertyNames(schema: JsonSchema): string[] {
  return [
    ...Object.keys(schema.properties ?? {}),
    ...Object.values(schema.properties ?? {}).flatMap(propertyNames),
    ...(schema.items ? propertyNames(schema.items) : []),
  ];
}

Deno.test("the schema passes the gateway's strict-mode rules", () => {
  assertEquals(schemaProblems(RECEIPT_PARSE_SCHEMA), []);
});

Deno.test("the schema has no field that could hold a card number, loyalty id or name", () => {
  const names = propertyNames(RECEIPT_PARSE_SCHEMA);
  assertEquals(
    names.filter((n) =>
      /card|loyalty|customer|cashier|client|iban|phone|email/i.test(n)
    ),
    ["loyalty_card_needed"],
  );
  assertEquals(
    (RECEIPT_PARSE_SCHEMA.properties!.lines.items!.properties!
      .loyalty_card_needed as JsonSchema).type,
    "boolean",
  );
});

Deno.test("valid output: header, lines and discount come back after one Spark 1.3 call", async () => {
  const { deps, requests, rows } = setup(completion(JSON.stringify(receipt())));

  const result = await runReceiptParse(INPUT, deps);

  assertEquals(result.model, "muse-spark-1.3");
  assertEquals(result.attempts, 1);
  assertEquals(result.data.shop, { chain: "Lidl", branch: "Calea Moșilor" });
  assertEquals(result.data.date, "2026-10-27");
  assertEquals(result.data.total, 10.28);
  assertEquals(result.data.lines.length, 2);
  const [garlic, cream] = result.data.lines;
  assertEquals(garlic.product_id, "p-garlic");
  assertEquals(garlic.new_product_name, null);
  assertEquals(garlic.pack_size, { amount: 250, unit: "g" });
  // The discount stays on its item (#41).
  assertEquals(
    [
      cream.regular_price,
      cream.discount,
      cream.paid_price,
      cream.discount_label,
      cream.loyalty_card_needed,
      cream.uncertain,
    ],
    [8.29, 3, 5.29, "Lidl Plus", true, false],
  );

  const body = requests[0].body as Body;
  assertEquals(body.model, "muse-spark-1.3");
  assertEquals(body.response_format.json_schema.name, "receipt-parse");
  assertEquals(body.response_format.json_schema.strict, true);
  assertEquals(body.reasoning_effort, "medium");
  assertEquals(body.max_tokens, RECEIPT_PARSE_TASK.maxTokens);
  assertEquals(rows.length, 1);
  assertEquals(rows[0].function, "receipt-parse");
  assertEquals(rows[0].household_id, "hh-1");
});

Deno.test("the request carries today's date, the candidates and every photo", async () => {
  const { deps, requests } = setup(completion(JSON.stringify(receipt())));

  await runReceiptParse({
    ...INPUT,
    images: [PHOTO, { ...PHOTO, mimeType: "image/png" }],
  }, deps);

  const user = (requests[0].body as Body).messages[1].content as Record<
    string,
    unknown
  >[];
  assertEquals(user.map((part) => part.type), [
    "text",
    "image_url",
    "image_url",
  ]);
  const text = user[0].text as string;
  assertStringIncludes(text, "Today is 2026-10-28.");
  assertStringIncludes(
    text,
    JSON.stringify([
      { id: "p-garlic", name: "Garlic" },
      { id: "p-cream", name: "Sour cream 20%", brand: "Napolact" },
    ]),
  );
  assertEquals(
    (user[1].image_url as { url: string }).url,
    "data:image/jpeg;base64,/9j/4AAQSkZJRg",
  );
  assertStringIncludes(
    (user[2].image_url as { url: string }).url,
    "data:image/png;base64,",
  );
});

Deno.test("no candidates: the prompt says every line is a new product", () => {
  const call = buildReceiptParseCall({ ...INPUT, candidates: [] });
  const parts = call.input as { type: string; text?: string }[];
  assertStringIncludes(parts[0].text!, "no candidate products");
});

Deno.test("locale: the system prompt names the language; the fixed part and the privacy rule are always there", async () => {
  const { deps, requests } = setup(
    completion(JSON.stringify(receipt())),
    completion(JSON.stringify(receipt())),
  );

  await runReceiptParse(INPUT, deps);
  await runReceiptParse({ ...INPUT, locale: "en_GB", candidates: [] }, deps);

  const [ro, en] = requests.map((r) =>
    (r.body as Body).messages[0].content as string
  );
  assertStringIncludes(ro, "Romanian (ro)");
  assertStringIncludes(en, "British English (en-GB)");
  for (const system of [ro, en]) {
    assert(system.startsWith(RECEIPT_PARSE_TASK.system));
    assertStringIncludes(system, "Never put personal data in any field");
    assertStringIncludes(system, "no payment card numbers");
    assertStringIncludes(system, "no loyalty-card or customer numbers");
    assertStringIncludes(system, "no names of the cashier or the customer");
    // raw_text must survive the language instruction untranslated.
    assertStringIncludes(system, "Never translate, expand or correct it");
  }
});

Deno.test("schema rejection: an invalid first reply is retried once", async () => {
  const bad = receipt();
  bad.lines[0].paid_price = -4.99;
  const { deps, requests, rows } = setup(
    completion(JSON.stringify(bad)),
    completion(JSON.stringify(receipt())),
  );

  const result = await runReceiptParse(INPUT, deps);

  assertEquals(result.attempts, 2);
  assertEquals(result.data.lines.length, 2);
  assertEquals(requests.length, 2);
  assertEquals(rows.length, 2);
});

Deno.test("schema rejection: wrong shapes twice end in invalid_output", async () => {
  const withLine = (change: Partial<ReceiptLine>) =>
    receipt({ lines: [line(change)] });
  const cases: unknown[] = [
    receipt({ currency: "lei" }),
    receipt({ time: "6:42 pm" }),
    receipt({ date: "27.10.2026" }),
    receipt({ total: -1 }),
    receipt({ shop: { chain: "Lidl" } as never }),
    withLine({ unit: "buc" as never }),
    withLine({ pack_size: { amount: 250 } as never }),
    withLine({ raw_text: "" }),
    withLine({ uncertain: "maybe" as never }),
    { ...receipt(), card_number: "4111" },
    { ...receipt(), lines: [{ ...line(), cashier: "Ana" }] },
    { ...receipt(), lines: "none" },
  ];
  for (const bad of cases) {
    const json = JSON.stringify(bad);
    const { deps } = setup(completion(json), completion(json));
    const err = await assertRejects(
      () => runReceiptParse(INPUT, deps),
      AiError,
    );
    assertEquals(err.code, "invalid_output", json.slice(0, 80));
  }
});

const CTX = { today: TODAY, candidateIds: new Set(["p-garlic", "p-cream"]) };

/** The raw_text of the lines that survive, given `texts` as model lines. */
function survivors(texts: string[], price: number): string[] {
  const lines = texts.map((raw_text) =>
    line({
      raw_text,
      name: "Something",
      paid_price: price,
      regular_price: price === 0 ? null : price,
      unit_price: null,
      product_id: null,
      new_product_name: null,
    })
  );
  return normaliseReceipt(receipt({ lines }), CTX).lines.map((l) => l.raw_text);
}

Deno.test("role: every non-item line from the reviews is dropped, with or without a price", () => {
  const texts = Object.values(NON_ITEM_LINES).flat();
  assertEquals(survivors(texts, 0), []);
  assertEquals(survivors(texts, 4.99), []);
  // With no price nothing is an item, whatever its words.
  assertEquals(survivors(UNPRICED_ONLY_LINES, 0), []);
  assertEquals(survivors(PRODUCT_LINES, 0), []);
});

Deno.test("role: every product line from the reviews is kept as printed when it has a price", () => {
  assertEquals(survivors(PRODUCT_LINES, 4.99), PRODUCT_LINES);
  // A fully discounted item is still an item.
  const free = normaliseReceipt(
    receipt({
      total: null,
      lines: [line({ paid_price: 0, regular_price: 4.99, discount: 4.99 })],
    }),
    CTX,
  );
  assertEquals(free.lines.length, 1);
});

Deno.test("personal data in the model's reply never reaches the result", async () => {
  const dirty = receipt({
    shop: {
      chain: "Mega Image 0721.23.45.67",
      branch: "Dorobanți 12 010573, tel 0721 234 567, Casier: Ioana Popescu",
    },
    lines: [
      line(),
      // Lines about the payment card, the loyalty card, the cashier and a
      // person, returned as items with and without a price.
      line({
        raw_text: "CARD 4111 1111 1111 1111 49,98",
        name: "Card payment",
        paid_price: 49.98,
        product_id: null,
        new_product_name: "Card payment",
      }),
      line({ raw_text: "VISA CLASSIC 4321", name: "Card", paid_price: 4.99 }),
      line({ raw_text: "APPLE PAY ...8765", name: "Pay", paid_price: 4.99 }),
      line({
        raw_text: "Card client: 9876 5432 1098",
        name: "Loyalty card",
        paid_price: 0,
        regular_price: null,
        product_id: null,
      }),
      line({
        raw_text: "KAUFLAND CARD XTRA 2700012345678",
        name: "Loyalty card",
        paid_price: 4.99,
      }),
      line({
        raw_text: "Casier: Ioana Popescu",
        name: "Ioana Popescu",
        paid_price: 4.99,
      }),
      // The guard also reads the name the model gave the line.
      line({ raw_text: "LAPTE 1L", name: "Card nr.5566", paid_price: 4.99 }),
      // A product line keeps its text; personal bits in its other fields go.
      line({
        raw_text: "SMANTANA 20% 400G 8,29 A",
        name: "Sour cream",
        regular_price: 8.29,
        paid_price: 5.29,
        discount: 3,
        discount_label: "Lidl Plus 12.345.678",
        loyalty_card_needed: true,
        product_id: null,
        new_product_name: "Smântână ana.pop@example.com AB12CD34EF",
      }),
    ],
  });
  const { deps } = setup(completion(JSON.stringify(dirty)));

  const result = await runReceiptParse(INPUT, deps);

  assertEquals(result.data.lines.map((l) => l.raw_text), [
    "GARL 250G 4,99 B",
    "SMANTANA 20% 400G 8,29 A",
  ]);
  assertEquals(result.data.shop, {
    chain: "Mega Image",
    branch: "Dorobanți 12 010573",
  });
  const cream = result.data.lines[1];
  assertEquals(cream.discount_label, "Lidl Plus");
  assertEquals(cream.new_product_name, "Smântână");
  const everything = JSON.stringify(result.data);
  for (
    const secret of [
      "4111",
      "4321",
      "8765",
      "9876",
      "2700012345678",
      "5566",
      "Popescu",
      "Ioana",
      "0721",
      "ana.pop",
      "345",
      "AB12CD34EF",
    ]
  ) {
    assert(!everything.includes(secret), `${secret} leaked: ${everything}`);
  }
});

Deno.test("free-text fields: a discount label or product name that is only a number becomes null or the plain name", () => {
  const out = normaliseReceipt(
    receipt({
      shop: { chain: "0721 234 567", branch: "2700012345678" },
      lines: [
        line({
          regular_price: 8.29,
          paid_price: 5.29,
          discount: 3,
          discount_label: "2700012345678",
          product_id: null,
          new_product_name: "5941355000688",
        }),
      ],
    }),
    CTX,
  );
  assertEquals(out.shop, { chain: null, branch: null });
  assertEquals(out.lines[0].discount_label, null);
  assertEquals(out.lines[0].new_product_name, "Garlic");
});

Deno.test("names: a label word in a product name stays, and an empty name never loses a priced line", () => {
  const item = (raw_text: string, name: string) =>
    line({ raw_text, name, product_id: null, new_product_name: name });
  const out = normaliseReceipt(
    receipt({
      lines: [
        item("FICAT COD 120G 8,99 B", "Ficat de cod"),
        item("COD FILE 400G 24,99 B", "Cod"),
        item("SAMSUNG A15 899,00", "Telefon mobil"),
        item("OMEGA 3-6-9 30CPS", "Omega-3-6-9"),
        // The name is only a number: the line is kept under its printed
        // text and flagged, the number is not copied anywhere.
        item("LAPTE 1L 5,99", "2700012345678"),
      ],
    }),
    CTX,
  );
  assertEquals(
    out.lines.map((l) => [l.name, l.new_product_name, l.uncertain]),
    [
      ["Ficat de cod", "Ficat de cod", false],
      ["Cod", "Cod", false],
      ["Telefon mobil", "Telefon mobil", false],
      ["Omega-3-6-9", "Omega-3-6-9", false],
      ["LAPTE 1L 5,99", "LAPTE 1L 5,99", true],
    ],
  );
  assert(!JSON.stringify(out).includes("2700012345678"));
});

Deno.test("units are the database's: pc for pieces, also as the default for a bare count", () => {
  assertEquals([...RECEIPT_UNITS].sort(), ["g", "kg", "l", "ml", "pc"]);
  assertStringIncludes(RECEIPT_PARSE_TASK.system, "unit pc");
  assert(!RECEIPT_PARSE_TASK.system.includes("unit piece"));
  const out = normaliseReceipt(
    receipt({ lines: [line({ quantity: 2, unit: null })] }),
    { today: TODAY, candidateIds: new Set(["p-garlic"]) },
  );
  assertEquals([out.lines[0].quantity, out.lines[0].unit], [2, "pc"]);
});

Deno.test("quantity: 0 is no quantity, and the line is flagged for review", () => {
  const out = normaliseReceipt(
    receipt({
      lines: [
        line({ quantity: 0, unit: "kg" }),
        line({ quantity: null, unit: "kg" }),
        line({ quantity: 1.2154, unit: "kg" }),
        // Rounds to 0: no quantity either, and no pack size.
        line({
          quantity: 0.0004,
          unit: "kg",
          pack_size: { amount: 0.0004, unit: "kg" },
        }),
      ],
    }),
    { today: TODAY, candidateIds: new Set(["p-garlic"]) },
  );
  assertEquals(out.lines.map((l) => [l.quantity, l.unit, l.uncertain]), [
    [null, null, true],
    [null, null, false],
    [1.215, "kg", false],
    [null, null, true],
  ]);
  assertEquals(out.lines.map((l) => l.pack_size), [
    { amount: 250, unit: "g" },
    { amount: 250, unit: "g" },
    { amount: 250, unit: "g" },
    null,
  ]);
});

Deno.test("total: lines that don't add up to it set total_uncertain", () => {
  const ctx = { today: TODAY, candidateIds: new Set(["p-garlic", "p-cream"]) };
  // 4.99 + 5.29 = 10.28
  assertEquals(normaliseReceipt(receipt(), ctx).total_uncertain, false);
  // Within a few cents of rounding.
  assertEquals(
    normaliseReceipt(receipt({ total: 10.3 }), ctx).total_uncertain,
    false,
  );
  // A missed line, and a doubled one.
  assertEquals(
    normaliseReceipt(receipt({ total: 14.27 }), ctx).total_uncertain,
    true,
  );
  assertEquals(
    normaliseReceipt(receipt({ lines: [line(), line(), line()] }), ctx)
      .total_uncertain,
    true,
  );
  // Nothing to compare: no total printed, or no lines read.
  assertEquals(
    normaliseReceipt(receipt({ total: null }), ctx).total_uncertain,
    false,
  );
  assertEquals(
    normaliseReceipt(receipt({ lines: [] }), ctx).total_uncertain,
    false,
  );
  // A payment line dropped for personal data doesn't count towards the sum.
  const withCard = receipt({
    lines: [
      ...receipt().lines,
      line({
        raw_text: "CARD VISA 1234 10,28",
        name: "Card",
        paid_price: 10.28,
      }),
    ],
  });
  assertEquals(normaliseReceipt(withCard, ctx).total_uncertain, false);
});

Deno.test("the model is never asked for total_uncertain; the token cap leaves room for a long receipt", () => {
  assert(!("total_uncertain" in RECEIPT_PARSE_SCHEMA.properties!));
  assert(RECEIPT_PARSE_TASK.maxTokens! >= 32_000);
});

Deno.test("matching: only candidate ids are kept; the rest become proposed new products", () => {
  const out = normaliseReceipt(
    receipt({
      lines: [
        line({ product_id: "p-garlic", new_product_name: "ignored" }),
        line({
          raw_text: "BANANE 1,2KG",
          name: "Bananas",
          product_id: "made-up-id",
          new_product_name: null,
        }),
        line({
          raw_text: "PAINE ALBA",
          name: "White bread",
          product_id: null,
          new_product_name: "Pâine albă",
        }),
        line({
          raw_text: "LAPTE 1L",
          name: "Milk",
          product_id: null,
          new_product_name: null,
        }),
      ],
    }),
    { today: TODAY, candidateIds: new Set(["p-garlic"]) },
  );

  assertEquals(
    out.lines.map((l) => [l.product_id, l.new_product_name, l.uncertain]),
    [
      ["p-garlic", null, false],
      [null, "Bananas", true], // invented id: propose new, flag for review
      [null, "Pâine albă", false],
      [null, "Milk", false], // neither set: fall back to the plain name
    ],
  );
});

Deno.test("prices: money is rounded and a line whose prices don't add up is flagged", () => {
  const out = normaliseReceipt(
    receipt({
      total: 10.279999999999999,
      lines: [
        line({
          paid_price: 5.290000000000001,
          regular_price: 8.29,
          discount: 3,
        }),
        line({
          raw_text: "A",
          name: "A",
          regular_price: 8.29,
          discount: 3,
          paid_price: 8.29,
        }),
        line({
          raw_text: "B",
          name: "B",
          regular_price: 5,
          discount: null,
          paid_price: 4,
        }),
        line({
          raw_text: "C",
          name: "C",
          regular_price: null,
          discount: null,
          paid_price: 4,
        }),
        line({
          raw_text: "D",
          name: "D",
          discount: 0,
          discount_label: "Promo",
        }),
      ],
    }),
    { today: TODAY, candidateIds: new Set(["p-garlic"]) },
  );

  assertEquals(out.total, 10.28);
  assertEquals(out.lines.map((l) => l.paid_price), [5.29, 8.29, 4, 4, 4.99]);
  assertEquals(out.lines.map((l) => l.uncertain), [
    false,
    true,
    true,
    false,
    false,
  ]);
  // A zero discount is no discount, and loses its label.
  assertEquals([out.lines[4].discount, out.lines[4].discount_label], [
    null,
    null,
  ]);
});

Deno.test("header: a purchase date in the future is dropped, other fields stay", () => {
  const out = normaliseReceipt(
    receipt({ date: "2026-10-29" }),
    { today: TODAY, candidateIds: new Set() },
  );
  assertEquals(out.date, null);
  assertEquals([out.time, out.currency, out.shop.chain], [
    "18:42",
    "RON",
    "Lidl",
  ]);
  assertEquals(
    normaliseReceipt(receipt({ date: "2026-10-28" }), {
      today: TODAY,
      candidateIds: new Set(),
    }).date,
    "2026-10-28",
  );
});

Deno.test("not a receipt: everything is emptied, whatever else the model returned", async () => {
  const junk = receipt({ is_receipt: false });
  const { deps } = setup(completion(JSON.stringify(junk)));

  const result = await runReceiptParse(INPUT, deps);

  assertEquals(result.data, {
    is_receipt: false,
    shop: { chain: null, branch: null },
    date: null,
    time: null,
    currency: null,
    total: null,
    total_uncertain: false,
    lines: [],
  });
});

Deno.test("input: an unusable request is a bad_request and nothing is sent", async () => {
  const { deps, requests } = setup();
  const many = (n: number): CandidateProduct[] =>
    Array.from(
      { length: n },
      (_, i) => ({ id: `p${i}`, name: `Product ${i}` }),
    );
  const bad: Partial<ReceiptParseInput>[] = [
    { images: [] },
    { images: Array(MAX_RECEIPT_PHOTOS + 1).fill(PHOTO) },
    { images: [{ type: "text", text: "hi" } as never] },
    { images: [{ ...PHOTO, mimeType: "image/heic" as never }] },
    { today: "2026-13-01" },
    { locale: "" },
    { candidates: many(MAX_CANDIDATES + 1) },
    { candidates: [{ id: "", name: "x" }] },
    { candidates: [{ id: "a", name: "  " }] },
    { candidates: "all" as never },
  ];
  for (const change of bad) {
    const err = await assertRejects(
      () => runReceiptParse({ ...INPUT, ...change }, deps),
      AiError,
    );
    assertEquals(err.code, "bad_request", JSON.stringify(change).slice(0, 80));
  }
  assertEquals(requests.length, 0);

  // At the limits, and with a very long candidate name, the call is built.
  const call = buildReceiptParseCall({
    ...INPUT,
    images: Array(MAX_RECEIPT_PHOTOS).fill(PHOTO),
    candidates: [...many(MAX_CANDIDATES - 1), {
      id: "long",
      name: "x".repeat(500),
    }],
  });
  const text = (call.input as { text?: string }[])[0].text!;
  assertStringIncludes(text, JSON.stringify("x".repeat(120)));
  assert(!text.includes("x".repeat(121)));
});
