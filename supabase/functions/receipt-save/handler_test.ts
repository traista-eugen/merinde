import { assertEquals } from "jsr:@std/assert@^1";
import { mockFetch } from "../_shared/ai/testing.ts";
import type { Backend } from "../_shared/receipts/backend.ts";
import type { SavePayload } from "../_shared/receipts/save-payload.ts";
import { handleSave } from "./handler.ts";

const HOUSEHOLD = "aaaaaaaa-aaaa-aaaa-aaaa-aaaaaaaaaaaa";
const USER = "11111111-1111-1111-1111-111111111111";
const GARLIC = "cccccccc-cccc-cccc-cccc-cccccccccccc";

const RECEIPT = {
  household_id: HOUSEHOLD,
  receipt_id: "dddddddd-dddd-dddd-dddd-dddddddddddd",
  shop: { chain: "Lidl", branch: "Cluj" },
  date: "2026-11-03",
  currency: "RON",
  total: 10.98,
  lines: [{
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
    corrected: true,
  }],
};

function setup(
  headers: Record<string, string>,
  body: unknown,
  replies: Response[],
) {
  const mock = mockFetch(replies);
  const backend: Backend = {
    fetch: mock.fetch,
    url: "http://db.test",
    anonKey: "anon",
    secretKey: "eyJlegacy",
  };
  const req = new Request("http://localhost/receipt-save", {
    method: "POST",
    headers,
    body: typeof body === "string" ? body : JSON.stringify(body),
  });
  return {
    run: () =>
      handleSave(req, { backend, now: () => new Date("2026-11-04T10:00:00Z") }),
    requests: mock.requests,
  };
}

const AUTH = { authorization: "Bearer user-token" };
const signedIn = () => Response.json({ id: USER });
const member = () => Response.json([{ user_id: USER }]);

Deno.test("receipt-save: needs a signed-in member", async () => {
  assertEquals((await setup({}, RECEIPT, []).run()).status, 401);
  const outsider = setup(AUTH, RECEIPT, [signedIn(), Response.json([])]);
  assertEquals((await outsider.run()).status, 403);
  assertEquals(outsider.requests.length, 2); // never reached save_receipt
});

Deno.test("receipt-save: saves the reviewed receipt through save_receipt, as the caller", async () => {
  const saved = { receipt_id: "r-1", pantry_items: 1, aliases: 1, prices: 1 };
  const t = setup(AUTH, RECEIPT, [signedIn(), member(), Response.json(saved)]);

  const res = await t.run();
  assertEquals(res.status, 200);
  assertEquals(await res.json(), saved);

  const call = t.requests[2];
  assertEquals(call.url, "http://db.test/rest/v1/rpc/save_receipt");
  // The legacy secret key is also the bearer token; the user's token never reaches the database call.
  assertEquals(call.headers.get("authorization"), "Bearer eyJlegacy");
  const args = call.body as {
    household: string;
    saved_by: string;
    receipt: SavePayload;
  };
  assertEquals([args.household, args.saved_by], [HOUSEHOLD, USER]);
  assertEquals(args.receipt.shop, {
    chain: "Lidl",
    branch: "Cluj",
    country: "RO",
  });
  const [line] = args.receipt.lines;
  assertEquals(line.alias_key, "garl 250g");
  assertEquals(line.stock, { quantity: 500, unit: "g" });
  assertEquals(line.price?.price_unit, "kg");
});

Deno.test("receipt-save: a bad receipt is a 400 that names the problem, and touches nothing", async () => {
  const t = setup(AUTH, { ...RECEIPT, date: "yesterday" }, [signedIn()]);
  const res = await t.run();
  assertEquals(res.status, 400);
  assertEquals((await res.json()).message, "date must be like 2026-11-04");
  assertEquals(t.requests.length, 1);

  const notJson = setup(AUTH, "{oops", [signedIn()]);
  assertEquals((await notJson.run()).status, 400);
});

Deno.test("receipt-save: saving the same receipt id twice is a 409, not a second receipt", async () => {
  const t = setup(AUTH, {
    ...RECEIPT,
    receipt_id: "dddddddd-dddd-dddd-dddd-dddddddddddd",
  }, [
    signedIn(),
    member(),
    Response.json({ code: "23505", message: "duplicate key" }, { status: 409 }),
  ]);
  const res = await t.run();
  assertEquals(res.status, 409);
  assertEquals((await res.json()).error, "already_saved");
});

Deno.test("receipt-save: database messages other than the function's own don't reach the app", async () => {
  const t = setup(AUTH, RECEIPT, [
    signedIn(),
    member(),
    Response.json({
      code: "23503",
      message: 'violates foreign key constraint "pantry_item_product_id_fkey"',
    }, { status: 409 }),
  ]);
  const res = await t.run();
  assertEquals(res.status, 400);
  assertEquals(await res.json(), { error: "bad_request" });
});
