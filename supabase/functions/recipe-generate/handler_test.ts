import { assert, assertEquals, assertStringIncludes } from "jsr:@std/assert@^1";
import { mockFetch } from "../_shared/ai/testing.ts";
import {
  aiDeps,
  messages,
  SPINACH_PIE,
} from "../_shared/ai/tasks/recipe-fixtures.ts";
import { handleRecipeGenerate } from "./handler.ts";

const HOUSEHOLD = "aaaaaaaa-aaaa-aaaa-aaaa-aaaaaaaaaaaa";
const ANA = "11111111-1111-1111-1111-111111111111";
const MIHAI = "22222222-2222-2222-2222-222222222222";

const MEMBERS = [
  {
    household_id: HOUSEHOLD,
    user_id: ANA,
    display_name: "Ioana",
    diets: ["vegetarian"],
    allergies: [],
  },
  {
    household_id: HOUSEHOLD,
    user_id: MIHAI,
    display_name: null,
    diets: [],
    allergies: ["nuts", "lactose"],
  },
];

const PANTRY_ROWS = [
  {
    product_id: "prod-spinach",
    quantity: 500,
    unit: "g",
    level: null,
    expires_on: "2026-10-30",
    product: { canonical_name: "spanac" },
  },
  {
    product_id: "prod-eggs",
    quantity: 6,
    unit: "pc",
    level: null,
    expires_on: "2026-11-10",
    product: { canonical_name: "ouă" },
  },
  {
    product_id: "prod-dill",
    quantity: 1,
    unit: "pc",
    level: null,
    expires_on: "2026-10-29",
    product: { canonical_name: "mărar" },
  },
  {
    product_id: "prod-salt",
    quantity: null,
    unit: null,
    level: "have",
    expires_on: null,
    product: { canonical_name: "sare" },
  },
];

const SAVED = [{
  recipe_id: "rec-1",
  variant_id: "var-1",
  version_id: "ver-1",
}];

const PIE = { title: "Plăcintă cu spanac", cover: 2, ...SPINACH_PIE };

function request(body: unknown, headers: Record<string, string> = {}) {
  return new Request("http://localhost/recipe-generate", {
    method: "POST",
    headers: { authorization: "Bearer user-token", ...headers },
    body: typeof body === "string" ? body : JSON.stringify(body),
  });
}

/**
 * Supabase Auth answers first (`auth`, the caller by default), then the database
 * answers with `replies` in order, and the AI with `outputs`. `db` lists the
 * database requests only.
 */
function setupAs(auth: Response, replies: Response[], ...outputs: unknown[]) {
  const mock = mockFetch([auth, ...replies]);
  const ai = aiDeps(...outputs);
  const call = (req: Request) =>
    handleRecipeGenerate(req, {
      supabaseUrl: "http://db.test/",
      publicKey: "anon-key",
      fetch: mock.fetch,
      ai: ai.deps,
      now: () => new Date("2026-10-28T10:00:00Z"),
    });
  return {
    call,
    get auth() {
      return mock.requests[0];
    },
    get db() {
      return mock.requests.slice(1);
    },
    ai,
  };
}

function setup(replies: Response[], ...outputs: unknown[]) {
  return setupAs(Response.json({ id: ANA }), replies, ...outputs);
}

Deno.test("generates, checks allergies and saves the Original variant, version 1", async () => {
  const t = setup(
    [Response.json(MEMBERS), Response.json(PANTRY_ROWS), Response.json(SAVED)],
    PIE,
  );

  const res = await t.call(
    request({
      request: "plăcintă cu spanac",
      locale: "ro",
      servings: 4,
      today: "2026-10-28",
    }),
  );
  const body = await res.json();

  assertEquals(res.status, 200);
  assertEquals(body.saved, true);
  assertEquals(body.recipe.id, "rec-1");
  assertEquals(body.recipe.variantId, "var-1");
  assertEquals(body.recipe.variantName, "Original");
  assertEquals(body.recipe.version, 1);
  assertEquals(body.recipe.title, "Plăcintă cu spanac");
  assertEquals(body.recipe.content.servings, 4);
  assertEquals(
    body.recipe.content.ingredients.map((i: { product_id: string | null }) =>
      i.product_id
    ),
    ["prod-spinach", "prod-eggs", "prod-dill", null, "prod-salt"],
  );
  assertEquals(body.allergyConflicts, []);
  assertEquals(body.uncheckedAllergies, []);
  assertEquals(body.eaters, [
    { userId: ANA, name: "Ioana" },
    { userId: MIHAI, name: "Member 2" },
  ]);

  // Read as the user, with the app's key (here the fallback), never a secret key.
  const [members, pantry, save] = t.db;
  assertEquals(
    members.url,
    "http://db.test/rest/v1/member?select=household_id,user_id,display_name,diets,allergies&order=joined_at",
  );
  assertEquals(members.headers.get("authorization"), "Bearer user-token");
  assertEquals(members.headers.get("apikey"), "anon-key");
  assertStringIncludes(pantry.url, `household_id=eq.${HOUSEHOLD}`);
  assertEquals(save.url, "http://db.test/rest/v1/rpc/create_recipe");
  const saved = save.body as Record<string, unknown>;
  assertEquals(saved.p_household_id, HOUSEHOLD);
  assertEquals(saved.p_title, "Plăcintă cu spanac");
  assertEquals(saved.p_cover_colour, 2);
  assertEquals(saved.p_change_note, 'Written from "plăcintă cu spanac"');

  // The prompt has everyone's allergies and the pantry, soonest expiry first.
  const { user } = messages(t.ai.requests[0]);
  assertStringIncludes(user, "- Ioana: diets: vegetarian");
  assertStringIncludes(user, "- Member 2: allergic to: nuts, lactose (milk)");
  assertStringIncludes(user, "[p1] mărar: 1 pc, expires 2026-10-29");
  assertStringIncludes(user, "Servings: 4");
  assertEquals(t.ai.rows[0].household_id, HOUSEHOLD);
  assertEquals(t.ai.rows[0].function, "recipe-generate");
});

Deno.test("the apikey header is passed on, and defaults apply", async () => {
  const t = setup(
    [Response.json(MEMBERS), Response.json(PANTRY_ROWS), Response.json(SAVED)],
    PIE,
  );

  const res = await t.call(
    request({ request: "soup" }, { apikey: "sb_publishable_x" }),
  );

  assertEquals(res.status, 200);
  assertEquals(t.db[0].headers.get("apikey"), "sb_publishable_x");
  const { user } = messages(t.ai.requests[0]);
  assertStringIncludes(user, "Servings: 4");
  assertStringIncludes(user, "today is 2026-10-28");
});

Deno.test("a pantry that is switched off is not read or sent", async () => {
  const t = setup([Response.json(MEMBERS), Response.json(SAVED)], PIE);

  const res = await t.call(request({ request: "soup", usePantry: false }));

  assertEquals(res.status, 200);
  assertEquals(t.db.length, 2);
  assert(messages(t.ai.requests[0]).user.endsWith("Pantry: not used."));
});

Deno.test("only the chosen members count as eaters", async () => {
  const t = setup([Response.json(MEMBERS), Response.json(SAVED)], PIE);

  const res = await t.call(
    request({ request: "soup", usePantry: false, eaters: [ANA] }),
  );

  assertEquals(res.status, 200);
  const { user } = messages(t.ai.requests[0]);
  assertStringIncludes(user, "Who's eating (1):");
  assert(!user.includes("nuts"));
});

Deno.test("a recipe that breaks an allergy is returned, not saved", async () => {
  const withMilk = {
    ...PIE,
    ingredients: [
      ...SPINACH_PIE.ingredients,
      {
        name: "telemea",
        quantity: 200,
        unit: "g",
        pantry_ref: null,
        allergens: ["milk"],
      },
    ],
  };
  const t = setup([Response.json(MEMBERS)], withMilk);

  const res = await t.call(request({ request: "pie", usePantry: false }));
  const body = await res.json();

  assertEquals(res.status, 200);
  assertEquals(body.saved, false);
  assertEquals(body.recipe.id, null);
  assertEquals(body.allergyConflicts.length > 0, true);
  assertEquals(t.db.length, 1, "nothing was written");
});

Deno.test("allergies the code can't check come back with a saved recipe", async () => {
  const members = [{ ...MEMBERS[0], allergies: ["kiwi"] }];
  const t = setup([Response.json(members), Response.json(SAVED)], PIE);

  const res = await t.call(request({ request: "pie", usePantry: false }));
  const body = await res.json();

  assertEquals(body.saved, true);
  assertEquals(body.uncheckedAllergies.length, 1);
});

Deno.test("a caller without a household gets 403 and nothing is generated", async () => {
  const t = setup([Response.json([])]);

  const res = await t.call(request({ request: "soup" }));

  assertEquals(res.status, 403);
  assertEquals((await res.json()).error, "no_household");
  assertEquals(t.ai.requests.length, 0);
});

Deno.test("no token is 401 without asking Auth; a token Auth refuses is 401", async () => {
  const none = setup([]);
  const res = await none.call(
    new Request("http://localhost/", {
      method: "POST",
      body: JSON.stringify({ request: "soup" }),
    }),
  );
  assertEquals(res.status, 401);
  assertEquals(none.db.length, 0);

  const refused = setupAs(new Response("{}", { status: 401 }), []);
  const bad = await refused.call(request({ request: "soup" }));
  assertEquals(bad.status, 401);
  assertEquals(refused.auth.url, "http://db.test/auth/v1/user");
  assertEquals(refused.auth.headers.get("authorization"), "Bearer user-token");
  assertEquals(refused.db.length, 0);
  assertEquals(refused.ai.requests.length, 0);
});

Deno.test("a secret key has no user behind it, so it is 401 and nothing is read", async () => {
  const t = setupAs(Response.json({ role: "service_role" }), []);

  const res = await t.call(request({ request: "soup" }));

  assertEquals(res.status, 401);
  assertEquals(t.db.length, 0);
  assertEquals(t.ai.requests.length, 0);
});

Deno.test("a user with no member row gets 403 and no AI call", async () => {
  const t = setupAs(
    Response.json({ id: "99999999-9999-9999-9999-999999999999" }),
    [Response.json(MEMBERS)],
  );

  const res = await t.call(request({ request: "soup" }));

  assertEquals(res.status, 403);
  assertEquals((await res.json()).error, "no_household");
  assertEquals(t.ai.requests.length, 0);
});

Deno.test("only POST is allowed", async () => {
  const t = setup([]);
  const res = await t.call(new Request("http://localhost/", { method: "GET" }));
  assertEquals(res.status, 405);
});

Deno.test("bad input is a 400 that says what's wrong, before any database or AI call", async () => {
  const cases: [unknown, string][] = [
    ["not json", "The body isn't JSON"],
    [[], "The body must be a JSON object"],
    [{}, "request is required"],
    [{ request: "   " }, "request is required"],
    [{ request: "x".repeat(501) }, "request is longer than 500 characters"],
    [{ request: "soup", servings: 0 }, "servings must be a whole number"],
    [{ request: "soup", today: "yesterday" }, "today must be a date"],
    [{ request: "soup", usePantry: "yes" }, "usePantry must be true or false"],
    [{ request: "soup", eaters: [] }, "eaters must list member user ids"],
    [{ request: "soup", locale: 5 }, "locale must be a string"],
  ];
  for (const [body, message] of cases) {
    const t = setup([]);
    const res = await t.call(request(body));
    assertEquals(res.status, 400, JSON.stringify(body));
    assertStringIncludes((await res.json()).message, message);
    assertEquals(t.db.length + t.ai.requests.length, 0);
  }
});

Deno.test("an eater from another household is refused", async () => {
  const t = setup([Response.json(MEMBERS)]);

  const res = await t.call(request({ request: "soup", eaters: ["zzz"] }));

  assertEquals(res.status, 400);
  assertStringIncludes(
    (await res.json()).message,
    "eaters must be members of your household",
  );
  assertEquals(t.ai.requests.length, 0);
});

Deno.test("an AI failure is a 502 and nothing is saved", async () => {
  const t = setup(
    [Response.json(MEMBERS)],
    { title: "x" },
    { title: "x" },
  );

  const res = await t.call(request({ request: "soup", usePantry: false }));

  assertEquals(res.status, 502);
  assertEquals((await res.json()).error, "invalid_output");
  assertEquals(t.db.length, 1);
});

Deno.test("a failed save is a 500, and the error text stays out of the reply", async () => {
  const t = setup(
    [
      Response.json(MEMBERS),
      Response.json({ message: "boom internal detail" }, { status: 500 }),
    ],
    PIE,
  );

  const res = await t.call(request({ request: "soup", usePantry: false }));

  assertEquals(res.status, 500);
  assertEquals(await res.json(), { error: "database" });
});

Deno.test("a long request is cut by code point in the change note, never mid-emoji", async () => {
  const long = "a".repeat(285) + "🥘🥘";
  const t = setup([Response.json(MEMBERS), Response.json(SAVED)], PIE);

  const res = await t.call(request({ request: long, usePantry: false }));

  assertEquals(res.status, 200);
  const note = (t.db[1].body as { p_change_note: string }).p_change_note;
  assertEquals(note, `Written from "${"a".repeat(280)}…"`);
  // Valid text: no lone surrogate, which Postgres would refuse.
  assertEquals(note.isWellFormed(), true);

  const emoji = "a".repeat(279) + "🥘🥘";
  const t2 = setup([Response.json(MEMBERS), Response.json(SAVED)], PIE);
  await t2.call(request({ request: emoji, usePantry: false }));
  const note2 = (t2.db[1].body as { p_change_note: string }).p_change_note;
  assertEquals(note2, `Written from "${"a".repeat(279)}🥘…"`);
  assertEquals(note2.isWellFormed(), true);
});

Deno.test("only the caller's household counts, even when the token sees every household", async () => {
  const other = {
    household_id: "bbbbbbbb-bbbb-bbbb-bbbb-bbbbbbbbbbbb",
    user_id: "33333333-3333-3333-3333-333333333333",
    display_name: "Străin",
    diets: [],
    allergies: ["peanuts"],
  };
  // The other household joined first, as it would for a token that skips RLS.
  const t = setup(
    [
      Response.json([other, ...MEMBERS]),
      Response.json([]),
      Response.json(SAVED),
    ],
    PIE,
  );

  const res = await t.call(request({ request: "soup" }));
  const body = await res.json();

  assertEquals(res.status, 200);
  assertStringIncludes(t.db[1].url, `household_id=eq.${HOUSEHOLD}`);
  assertEquals(
    (t.db[2].body as { p_household_id: string }).p_household_id,
    HOUSEHOLD,
  );
  const { user } = messages(t.ai.requests[0]);
  assertStringIncludes(user, "Who's eating (2):");
  assert(!user.includes("Străin") && !user.includes("peanuts"));
  assertEquals(body.eaters.map((e: { userId: string }) => e.userId), [
    ANA,
    MIHAI,
  ]);
  assertEquals(t.ai.rows[0].household_id, HOUSEHOLD);
});

Deno.test("an unnamed member keeps the same label whoever else is eating", async () => {
  const t = setup([Response.json(MEMBERS), Response.json(SAVED)], PIE);

  const res = await t.call(
    request({ request: "soup", usePantry: false, eaters: [MIHAI] }),
  );
  const body = await res.json();

  assertEquals(body.eaters, [{ userId: MIHAI, name: "Member 2" }]);
  assertStringIncludes(
    messages(t.ai.requests[0]).user,
    "- Member 2: allergic to",
  );
});
