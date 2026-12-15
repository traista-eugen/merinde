import { assert, assertEquals } from "jsr:@std/assert@^1";
import { completion, memorySink, mockFetch } from "../_shared/ai/testing.ts";
import type { ReceiptModelOutput } from "../_shared/ai/tasks/receipt-parse.ts";
import type { Backend } from "../_shared/receipts/backend.ts";
import { handleParse } from "./handler.ts";

const HOUSEHOLD = "aaaaaaaa-aaaa-aaaa-aaaa-aaaaaaaaaaaa";
const USER = "11111111-1111-1111-1111-111111111111";
const GARLIC = "cccccccc-cccc-cccc-cccc-cccccccccccc";
const ONION = "cccccccc-cccc-cccc-cccc-000000000002";
const JPEG = new Uint8Array([0xff, 0xd8, 0xff, 0xe0, 0, 0x10]);

const model = (
  lines: Partial<ReceiptModelOutput["lines"][number]>[],
): ReceiptModelOutput => ({
  is_receipt: true,
  shop: { chain: "Lidl", branch: "Cluj" },
  date: "2026-11-03",
  time: "18:30",
  currency: "RON",
  total: 10,
  lines: lines.map((l) => ({
    raw_text: "GARL 250G 4,99 B",
    name: "Garlic",
    quantity: 1,
    unit: "pc",
    unit_price: 5,
    regular_price: 5,
    paid_price: 5,
    discount: null,
    discount_label: null,
    loyalty_card_needed: false,
    pack_size: null,
    is_food: true,
    product_id: null,
    new_product_name: "Garlic",
    uncertain: false,
    ...l,
  })),
});

const json = (body: unknown) => Response.json(body);
const photoReply = () => new Response(JPEG);

function setup(
  headers: Record<string, string>,
  body: unknown,
  backendReplies: Response[],
  aiReplies: Response[] = [],
) {
  const backendMock = mockFetch(backendReplies);
  const aiMock = mockFetch(aiReplies);
  const usage = memorySink();
  const backend: Backend = {
    fetch: backendMock.fetch,
    url: "http://db.test",
    anonKey: "anon",
    secretKey: "sb_secret_abc",
  };
  const req = new Request("http://localhost/receipt-parse", {
    method: "POST",
    headers,
    body: JSON.stringify(body),
  });
  return {
    run: () =>
      handleParse(req, {
        backend,
        ai: { fetch: aiMock.fetch, apiKey: "k", usageSink: usage.sink },
      }),
    backend: backendMock.requests,
    ai: aiMock.requests,
  };
}

const REQUEST = {
  household_id: HOUSEHOLD,
  photo_paths: [`${HOUSEHOLD}/r1.jpg`],
  locale: "ro",
  today: "2026-11-04",
};
const AUTH = { authorization: "Bearer user-token" };

Deno.test("receipt-parse: a caller without a valid token gets 401 and nothing is read", async () => {
  const t = setup({}, REQUEST, []);
  assertEquals((await t.run()).status, 401);
  const forged = setup(AUTH, REQUEST, [new Response("{}", { status: 401 })]);
  assertEquals((await forged.run()).status, 401);
  assertEquals(forged.ai.length, 0);
});

Deno.test("receipt-parse: someone outside the household gets 403 and spends no AI credit", async () => {
  const t = setup(AUTH, REQUEST, [json({ id: USER }), json([])]);
  assertEquals((await t.run()).status, 403);
  assertEquals(t.ai.length, 0);
});

Deno.test("receipt-parse: a photo outside the household's folder is refused before anything is read", async () => {
  const other = {
    ...REQUEST,
    photo_paths: ["bbbbbbbb-bbbb-bbbb-bbbb-bbbbbbbbbbbb/r1.jpg"],
  };
  const t = setup(AUTH, other, [json({ id: USER })]);
  const res = await t.run();
  assertEquals(res.status, 400);
  assertEquals(t.backend.length, 1); // only the token check
});

Deno.test("receipt-parse: a known alias at the chain decides the match, the AI's pick fills the rest", async () => {
  const t = setup(AUTH, REQUEST, [
    json({ id: USER }),
    json([{ user_id: USER }]),
    photoReply(),
    json([
      { id: GARLIC, canonical_name: "Garlic" },
      { id: ONION, canonical_name: "Onion" },
    ]),
    json([{
      raw_text: "garl 250g",
      product_id: ONION,
      canonical_name: "Onion",
    }]),
  ], [
    completion(JSON.stringify(model([
      {
        raw_text: "GARL 250G 4,99 B",
        product_id: GARLIC,
        new_product_name: null,
      },
      {
        raw_text: "CEAPA ROSIE KG",
        name: "Red onion",
        product_id: ONION,
        new_product_name: null,
      },
      {
        raw_text: "SOS ROSII BIO",
        name: "Tomato sauce",
        new_product_name: "Tomato sauce",
      },
    ]))),
  ]);

  const res = await t.run();
  assertEquals(res.status, 200);
  const body = await res.json();

  const [alias, ai, fresh] = body.lines;
  assertEquals([alias.match, alias.product_id, alias.product], [
    "alias",
    ONION,
    { id: ONION, name: "Onion" },
  ]);
  assertEquals([ai.match, ai.product], ["ai", { id: ONION, name: "Onion" }]);
  assertEquals([fresh.match, fresh.product, fresh.new_product_name], [
    "new",
    null,
    "Tomato sauce",
  ]);
  assertEquals(body.shop, { chain: "Lidl", branch: "Cluj" });

  // The lookup is for that chain, by the normalised text, one key per distinct line.
  const lookup = t.backend[4];
  assertEquals(lookup.url, "http://db.test/rest/v1/rpc/match_receipt_aliases");
  assertEquals(lookup.body, {
    chain_name: "Lidl",
    keys: ["garl 250g", "ceapa rosie kg", "sos rosii bio"],
  });
  // The photo is read from the household's folder with the secret key, never sent as a URL.
  assertEquals(
    t.backend[2].url,
    `http://db.test/storage/v1/object/receipts/${HOUSEHOLD}/r1.jpg`,
  );
  assertEquals(t.backend[2].headers.get("apikey"), "sb_secret_abc");
  assert(JSON.stringify(t.ai[0].body).includes("data:image/jpeg;base64,"));
});

Deno.test("receipt-parse: a photo that isn't a receipt comes back empty, with no alias lookup", async () => {
  const t = setup(AUTH, REQUEST, [
    json({ id: USER }),
    json([{ user_id: USER }]),
    photoReply(),
    json([]),
  ], [completion(JSON.stringify({ ...model([]), is_receipt: false }))]);
  const body = await (await t.run()).json();
  assertEquals([body.is_receipt, body.lines], [false, []]);
  assertEquals(t.backend.length, 4);
});

Deno.test("receipt-parse: a file that isn't a JPEG, PNG or WebP is refused", async () => {
  const t = setup(AUTH, REQUEST, [
    json({ id: USER }),
    json([{ user_id: USER }]),
    new Response(new Uint8Array([0, 0, 0, 0x18, 0x66, 0x74, 0x79, 0x70])), // HEIC
  ]);
  const res = await t.run();
  assertEquals(res.status, 400);
  assertEquals(t.ai.length, 0);
});
