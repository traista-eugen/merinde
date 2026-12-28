import { assert, assertEquals } from "jsr:@std/assert@^1";
import { completion, memorySink, mockFetch } from "../_shared/ai/testing.ts";
import { handlePantryParse } from "./handler.ts";

const USER = "11111111-1111-1111-1111-111111111111";
const HOUSEHOLD = "aaaaaaaa-aaaa-aaaa-aaaa-aaaaaaaaaaaa";
const SUPABASE = "https://x.supabase.co";

const AI_REPLY = JSON.stringify({
  items: [
    {
      name: "cartofi",
      action: "add",
      quantity: 2,
      unit: "kg",
      level: null,
      expires_on: "2026-12-12",
      expiry_estimated: true,
    },
    {
      name: "lapte",
      action: "add",
      quantity: null,
      unit: null,
      level: "have",
      expires_on: "2026-10-01",
      expiry_estimated: true,
    },
    {
      name: "spanac",
      action: "add",
      quantity: 1,
      unit: "pc",
      level: null,
      expires_on: null,
      expiry_estimated: false,
    },
  ],
});

const BODY = {
  household_id: HOUSEHOLD,
  text: "2 kg cartofi, lapte, un spanac",
  locale: "ro",
  today: "2026-10-28",
};

function call(body: unknown, headers: Record<string, string> | null = {
  authorization: "Bearer user-jwt",
  apikey: "sb_publishable_1",
}, method = "POST") {
  return new Request(`${SUPABASE}/functions/v1/pantry-parse`, {
    method,
    headers: headers ?? {},
    body: typeof body === "string" ? body : JSON.stringify(body),
  });
}

/** A handler wired to a single mock fetch, which answers Supabase and Meta in call order. */
function setup(...replies: Parameters<typeof mockFetch>[0]) {
  const mock = mockFetch(replies);
  const usage = memorySink();
  return {
    requests: mock.requests,
    rows: usage.rows,
    deps: {
      supabaseUrl: SUPABASE,
      fetch: mock.fetch,
      ai: { fetch: mock.fetch, apiKey: "test-key", usageSink: usage.sink },
    },
  };
}

const signedIn = () => Response.json({ id: USER });
const member = () => Response.json([{ household_id: HOUSEHOLD }]);
const notMember = () => Response.json([]);

Deno.test("pantry-parse: parses the list and matches items to the catalogue", async () => {
  const { deps, requests, rows } = setup(
    signedIn(),
    member(),
    completion(AI_REPLY, { promptTokens: 900, completionTokens: 300 }),
    Response.json([
      {
        ordinal: 1,
        product_id: "00000000-0000-0000-0000-0000000000a1",
        canonical_name: "Cartofi",
        default_unit: "kg",
        score: 1,
      },
      {
        ordinal: 2,
        product_id: "00000000-0000-0000-0000-0000000000a2",
        canonical_name: "Lapte",
        default_unit: "l",
        score: 0.8333333,
      },
    ]),
  );

  const res = await handlePantryParse(call(BODY), deps);

  assertEquals(res.status, 200);
  assertEquals(await res.json(), {
    items: [
      {
        name: "cartofi",
        action: "add",
        quantity: 2,
        unit: "kg",
        level: null,
        expires_on: "2026-12-12",
        expiry_estimated: true,
        product: {
          id: "00000000-0000-0000-0000-0000000000a1",
          name: "Cartofi",
          default_unit: "kg",
          score: 1,
        },
      },
      {
        name: "lapte",
        action: "add",
        quantity: null,
        unit: null,
        level: "have",
        // An estimate in the past is dropped by the task's repair step.
        expires_on: null,
        expiry_estimated: false,
        product: {
          id: "00000000-0000-0000-0000-0000000000a2",
          name: "Lapte",
          default_unit: "l",
          score: 0.83,
        },
      },
      {
        name: "spanac",
        action: "add",
        quantity: 1,
        unit: "pc",
        level: null,
        expires_on: null,
        expiry_estimated: false,
        product: null,
      },
    ],
    usage: { prompt_tokens: 900, completion_tokens: 300 },
  });

  // Auth and membership are checked as the user, before the AI call.
  assertEquals(requests[0].url, `${SUPABASE}/auth/v1/user`);
  assertEquals(requests[1].url.startsWith(`${SUPABASE}/rest/v1/member?`), true);
  assertEquals(requests[1].headers.get("authorization"), "Bearer user-jwt");
  // The matching call sends the names in order, as the user.
  assertEquals(requests[3].url, `${SUPABASE}/rest/v1/rpc/match_products`);
  assertEquals(requests[3].body, { names: ["cartofi", "lapte", "spanac"] });
  assertEquals(requests[3].headers.get("authorization"), "Bearer user-jwt");
  // The text reaches the model as data, the household is logged with the usage.
  const aiBody = requests[2].body as { messages: { content: unknown }[] };
  assert(JSON.stringify(aiBody).includes("2 kg cartofi, lapte, un spanac"));
  assertEquals(rows.length, 1);
  assertEquals(rows[0].function, "pantry-parse");
  assertEquals(rows[0].household_id, HOUSEHOLD);
});

Deno.test("pantry-parse: shopping_list tells the model it's things to buy", async () => {
  for (const shopping_list of [true, "yes", undefined]) {
    const { deps, requests } = setup(
      signedIn(),
      member(),
      completion(JSON.stringify({ items: [] })),
    );
    const res = await handlePantryParse(call({ ...BODY, shopping_list }), deps);
    assertEquals(res.status, 200);
    assertEquals(
      JSON.stringify(requests[2].body).includes("The note is a shopping list."),
      shopping_list === true,
    );
  }
});

Deno.test("pantry-parse: an empty result skips the matching call", async () => {
  const { deps, requests } = setup(
    signedIn(),
    member(),
    completion('{"items": []}'),
  );
  const res = await handlePantryParse(call(BODY), deps);
  assertEquals(res.status, 200);
  assertEquals((await res.json()).items, []);
  assertEquals(requests.length, 3);
});

Deno.test("pantry-parse: if matching fails the items still come back, unmatched", async () => {
  const { deps } = setup(
    signedIn(),
    member(),
    completion(AI_REPLY),
    new Response("db down", { status: 500 }),
  );
  const res = await handlePantryParse(call(BODY), deps);
  assertEquals(res.status, 200);
  const { items } = await res.json();
  assertEquals(items.length, 3);
  assertEquals(items.map((i: { product: unknown }) => i.product), [
    null,
    null,
    null,
  ]);
});

Deno.test("pantry-parse: callers without a valid user token get 401 and spend nothing", async () => {
  const none = setup();
  const missing: (Record<string, string> | null)[] = [
    null,
    { apikey: "k" },
    { authorization: "Bearer t" },
  ];
  for (const headers of missing) {
    const res = await handlePantryParse(call(BODY, headers), none.deps);
    assertEquals(res.status, 401);
    await res.body?.cancel();
  }
  assertEquals(none.requests.length, 0);

  const rejected = setup(new Response('{"msg":"bad jwt"}', { status: 401 }));
  const res = await handlePantryParse(call(BODY), rejected.deps);
  assertEquals(res.status, 401);
  assertEquals(await res.json(), { error: "unauthorized" });
  assertEquals(rejected.requests.length, 1);
});

Deno.test("pantry-parse: someone else's household gets 403 and spends nothing", async () => {
  const { deps, requests, rows } = setup(signedIn(), notMember());
  const res = await handlePantryParse(call(BODY), deps);
  assertEquals(res.status, 403);
  assertEquals(await res.json(), { error: "forbidden" });
  assertEquals(requests.length, 2);
  assertEquals(rows, []);
});

Deno.test("pantry-parse: bad requests get 400 before any AI call", async () => {
  const cases: [string, unknown][] = [
    ["not json", "{"],
    ["an array", []],
    ["no household", { ...BODY, household_id: undefined }],
    ["a household that isn't a UUID", { ...BODY, household_id: "abc" }],
  ];
  for (const [name, body] of cases) {
    const { deps, requests } = setup(signedIn());
    const res = await handlePantryParse(call(body), deps);
    assertEquals(res.status, 400, name);
    assertEquals((await res.json()).error, "bad_request", name);
    assertEquals(requests.length, 1, name);
  }

  // Member, but the list or the date is unusable: refused before the model is called.
  for (
    const body of [
      { ...BODY, text: "   " },
      { ...BODY, text: undefined },
      { ...BODY, text: "x".repeat(4001) },
      { ...BODY, today: "tomorrow" },
      { ...BODY, today: undefined },
    ]
  ) {
    const { deps, requests } = setup(signedIn(), member());
    const res = await handlePantryParse(call(body), deps);
    assertEquals(res.status, 400);
    assertEquals(requests.length, 2);
    await res.body?.cancel();
  }
});

Deno.test("pantry-parse: only POST", async () => {
  const { deps, requests } = setup();
  const res = await handlePantryParse(call(undefined, undefined, "GET"), deps);
  assertEquals(res.status, 405);
  assertEquals(requests.length, 0);
});

Deno.test("pantry-parse: model problems map to status codes without leaking details", async () => {
  const upstream = setup(
    signedIn(),
    member(),
    new Response('{"error":"invalid api key"}', { status: 401 }),
  );
  const res = await handlePantryParse(call(BODY), upstream.deps);
  assertEquals(res.status, 502);
  assertEquals(await res.json(), { error: "upstream" });

  const invalid = setup(
    signedIn(),
    member(),
    completion("{}"),
    completion("{}"),
  );
  const res2 = await handlePantryParse(call(BODY), invalid.deps);
  assertEquals(res2.status, 502);
  assertEquals(await res2.json(), { error: "invalid_output" });
});

Deno.test("pantry-parse: a failing membership lookup is a server error, not a 403", async () => {
  const { deps } = setup(signedIn(), new Response("boom", { status: 500 }));
  const res = await handlePantryParse(call(BODY), deps);
  assertEquals(res.status, 500);
  assertEquals(await res.json(), { error: "internal" });
});
