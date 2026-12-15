import { assertEquals, assertThrows } from "jsr:@std/assert@^1";
import { AiError } from "../ai/mod.ts";
import {
  buildSavePayload,
  photoInFolder,
  priceOf,
  stockOf,
} from "./save-payload.ts";

const HOUSEHOLD = "aaaaaaaa-aaaa-aaaa-aaaa-aaaaaaaaaaaa";
const GARLIC = "cccccccc-cccc-cccc-cccc-cccccccccccc";
const TODAY = "2026-11-04";

const line = (extra: Record<string, unknown> = {}) => ({
  raw_text: "GARL 250G 2 x 5,49 10,98 B",
  quantity: 2,
  unit: "pc",
  unit_price: 5.49,
  regular_price: 10.98,
  paid_price: 10.98,
  discount: null,
  loyalty_card_needed: false,
  pack_size: { amount: 250, unit: "g" },
  is_food: true,
  product_id: GARLIC,
  new_product_name: null,
  corrected: false,
  ...extra,
});

const receipt = (extra: Record<string, unknown> = {}) => ({
  household_id: HOUSEHOLD,
  receipt_id: "dddddddd-dddd-dddd-dddd-dddddddddddd",
  shop: { chain: "Lidl", branch: "Calea Moșilor" },
  date: "2026-11-03",
  currency: "RON",
  total: 10.98,
  lines: [line()],
  ...extra,
});

function rejects(input: unknown, message: RegExp) {
  const err = assertThrows(() => buildSavePayload(input, TODAY), AiError);
  assertEquals(err.code, "bad_request");
  assertEquals(message.test(err.message), true, err.message);
}

Deno.test("buildSavePayload: a reviewed receipt becomes the database payload", () => {
  const { householdId, receipt: payload } = buildSavePayload(receipt(), TODAY);
  assertEquals(householdId, HOUSEHOLD);
  assertEquals(payload.shop, {
    chain: "Lidl",
    branch: "Calea Moșilor",
    country: "RO",
  });
  assertEquals(payload.purchased_on, "2026-11-03");
  assertEquals(payload.lines.length, 1);
  const [l] = payload.lines;
  assertEquals(l.stock, { quantity: 500, unit: "g" });
  assertEquals(l.price, {
    price_paid: 5.49,
    regular_price: null,
    unit_price: 21.96,
    price_unit: "kg",
  });
  assertEquals(l.alias_key, null);
  assertEquals(l.unit_price, 5.49);
});

Deno.test("buildSavePayload: only a corrected food line becomes an alias, under its normalised key", () => {
  const { receipt: payload } = buildSavePayload(
    receipt({
      lines: [
        line({ corrected: true }),
        line({ is_food: false, corrected: true, product_id: null }),
      ],
    }),
    TODAY,
  );
  assertEquals(payload.lines[0].alias_key, "garl 250g");
  assertEquals(payload.lines[1].alias_key, null);
});

Deno.test("buildSavePayload: a non-food line is spending only", () => {
  const { receipt: payload } = buildSavePayload(
    receipt({
      lines: [line({ is_food: false, product_id: null, raw_text: "SAC BIO" })],
    }),
    TODAY,
  );
  const [l] = payload.lines;
  assertEquals([l.product_id, l.new_product_name, l.stock, l.price], [
    null,
    null,
    null,
    null,
  ]);
});

Deno.test("buildSavePayload: a new product keeps its scrubbed name", () => {
  const { receipt: payload } = buildSavePayload(
    receipt({
      lines: [
        line({ product_id: null, new_product_name: "  Usturoi   proaspăt " }),
      ],
    }),
    TODAY,
  );
  assertEquals(payload.lines[0].new_product_name, "Usturoi proaspăt");
});

Deno.test("buildSavePayload: a food line needs exactly one of a product and a new name", () => {
  rejects(
    receipt({ lines: [line({ product_id: null })] }),
    /product_id or a new_product_name/,
  );
  rejects(
    receipt({ lines: [line({ new_product_name: "Usturoi" })] }),
    /product_id or a new_product_name/,
  );
});

Deno.test("buildSavePayload: personal data is refused or scrubbed, never stored", () => {
  rejects(
    receipt({ lines: [line({ raw_text: "CARD VISA **** 4242" })] }),
    /personal data/,
  );
  rejects(
    receipt({ lines: [line({ raw_text: "Card Lidl Plus 1234567890123" })] }),
    /personal data/,
  );
  const { receipt: payload } = buildSavePayload(
    receipt({ shop: { chain: "Lidl", branch: "Cluj, tel 0723 456 789" } }),
    TODAY,
  );
  assertEquals(payload.shop.branch, "Cluj");
});

Deno.test("buildSavePayload: rejects what the database can't take", () => {
  rejects(receipt({ household_id: "nope" }), /household_id/);
  rejects(receipt({ shop: { chain: "  " } }), /chain/);
  rejects(receipt({ date: "03.11.2026" }), /date/);
  rejects(receipt({ date: "2026-11-09" }), /future/);
  rejects(receipt({ currency: "lei" }), /currency/);
  rejects(receipt({ lines: [] }), /no lines/);
  rejects(receipt({ lines: [line({ quantity: 0 })] }), /quantity/);
  rejects(receipt({ lines: [line({ unit: "oz" })] }), /unit/);
  rejects(receipt({ lines: [line({ paid_price: -1 })] }), /paid_price/);
  rejects(receipt({ photo_path: `${HOUSEHOLD}/../x.jpg` }), /photo_path/);
  rejects(
    receipt({ photo_path: "bbbbbbbb-bbbb-bbbb-bbbb-bbbbbbbbbbbb/x.jpg" }),
    /photo_path/,
  );
});

Deno.test("buildSavePayload: tomorrow's date passes for a phone ahead of the server", () => {
  buildSavePayload(receipt({ date: "2026-11-05" }), TODAY);
});

Deno.test("photoInFolder: the database's rule", () => {
  assertEquals(photoInFolder(`${HOUSEHOLD}/a-1_b.jpg`, HOUSEHOLD), true);
  assertEquals(photoInFolder(`${HOUSEHOLD}/.hidden`, HOUSEHOLD), false);
  assertEquals(photoInFolder(`${HOUSEHOLD}/%2e%2e/x`, HOUSEHOLD), false);
  assertEquals(photoInFolder(`${HOUSEHOLD}`, HOUSEHOLD), false);
});

Deno.test("stockOf: pieces of a known pack become an amount", () => {
  assertEquals(stockOf(2, "pc", { amount: 250, unit: "g" }), {
    quantity: 500,
    unit: "g",
  });
  assertEquals(stockOf(6, "pc", null), { quantity: 6, unit: "pc" });
  assertEquals(stockOf(0.35, "kg", null), { quantity: 0.35, unit: "kg" });
});

Deno.test("priceOf: by piece, by weight and by pack, with the discount as the regular price", () => {
  // Loose, by weight: 0.35 kg for 5.60 is 16 per kg.
  assertEquals(
    priceOf({
      paid: 5.6,
      regular: 5.6,
      discount: 0,
      quantity: 0.35,
      unit: "kg",
      pack: null,
    }),
    { price_paid: 16, regular_price: null, unit_price: 16, price_unit: "kg" },
  );
  // 500 g for 6 is 12 per kg.
  assertEquals(
    priceOf({
      paid: 6,
      regular: 6,
      discount: 0,
      quantity: 500,
      unit: "g",
      pack: null,
    }),
    { price_paid: 12, regular_price: null, unit_price: 12, price_unit: "kg" },
  );
  // 3 bottles of 1.5 L for 18 with 3 off: 6 per bottle (7 before), 4 per litre.
  assertEquals(
    priceOf({
      paid: 18,
      regular: 21,
      discount: 3,
      quantity: 3,
      unit: "pc",
      pack: { amount: 1.5, unit: "l" },
    }),
    { price_paid: 6, regular_price: 7, unit_price: 4, price_unit: "l" },
  );
  // 10 eggs for 12 is 1.20 each.
  assertEquals(
    priceOf({
      paid: 12,
      regular: 12,
      discount: 0,
      quantity: 1,
      unit: "pc",
      pack: { amount: 10, unit: "pc" },
    }),
    { price_paid: 12, regular_price: null, unit_price: 1.2, price_unit: "pc" },
  );
  // No pack size: by the piece.
  assertEquals(
    priceOf({
      paid: 3,
      regular: 3,
      discount: 0,
      quantity: 1,
      unit: "pc",
      pack: null,
    }),
    { price_paid: 3, regular_price: null, unit_price: 3, price_unit: "pc" },
  );
});

Deno.test("priceOf: a free line says nothing about the shop's prices", () => {
  assertEquals(
    priceOf({
      paid: 0,
      regular: 4,
      discount: 4,
      quantity: 1,
      unit: "pc",
      pack: null,
    }),
    null,
  );
});

Deno.test("buildSavePayload: a new product name is checked like the AI's names before it joins the shared catalogue", () => {
  const named = (new_product_name: unknown) =>
    receipt({ lines: [line({ product_id: null, new_product_name })] });
  rejects(named("x".repeat(101)), /at most 100/);
  rejects(named({ a: 1 }), /must be text/);
  rejects(named(["Usturoi"]), /must be text/);
  rejects(named("VISA 4242"), /personal data/);
  rejects(named("Card Lidl Plus 1234567890123"), /personal data/);
  rejects(named("   "), /no usable text/);
  const ok = buildSavePayload(named("x".repeat(100)), TODAY);
  assertEquals(ok.receipt.lines[0].new_product_name, "x".repeat(100));
});

Deno.test("buildSavePayload: the shop's currency is decided by its country, not by the first saver", () => {
  rejects(
    receipt({ shop: { chain: "Lidl", country: "ZZ" } }),
    /ZZ aren't supported/,
  );
  rejects(receipt({ currency: "EUR" }), /in RON, not EUR/);
  rejects(receipt({ currency: "XXX" }), /in RON, not XXX/);
  rejects(
    receipt({ shop: { chain: "Lidl", country: "DE" } }),
    /in EUR, not RON/,
  );
  const de = buildSavePayload(
    receipt({ shop: { chain: "Lidl", country: "DE" }, currency: "EUR" }),
    TODAY,
  );
  assertEquals(de.receipt.shop.country, "DE");
});

Deno.test("buildSavePayload: a receipt id from the app is required, so a retry is always recognised", () => {
  rejects(receipt({ receipt_id: undefined }), /receipt_id/);
  rejects(receipt({ receipt_id: "not-a-uuid" }), /receipt_id/);
  assertEquals(
    buildSavePayload(receipt(), TODAY).receipt.id,
    "dddddddd-dddd-dddd-dddd-dddddddddddd",
  );
});

Deno.test("buildSavePayload: amounts that would overflow a column are refused", () => {
  rejects(
    receipt({
      lines: [
        line({ quantity: 100000, pack_size: { amount: 100000, unit: "g" } }),
      ],
    }),
    /too large/,
  );
});

Deno.test("priceOf: a price that rounds to 0 or overflows is not pooled", () => {
  // 100000 packs of 250 g for 10.98: each piece costs a thousandth of a cent.
  assertEquals(
    priceOf({
      paid: 10.98,
      regular: 10.98,
      discount: 0,
      quantity: 100000,
      unit: "pc",
      pack: { amount: 250, unit: "g" },
    }),
    null,
  );
  // 1,000,000 for 0.001 g is 1e12 per kg.
  assertEquals(
    priceOf({
      paid: 1_000_000,
      regular: 1_000_000,
      discount: 0,
      quantity: 0.001,
      unit: "g",
      pack: null,
    }),
    null,
  );
});
