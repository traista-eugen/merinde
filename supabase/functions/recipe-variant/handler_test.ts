import { assertEquals, assertStringIncludes } from "jsr:@std/assert@^1";
import { mockFetch } from "../_shared/ai/testing.ts";
import {
  aiDeps,
  ingredient,
  messages,
  SPINACH_PIE,
  STORED_PIE,
} from "../_shared/ai/tasks/recipe-fixtures.ts";
import { handleRecipeVariant } from "./handler.ts";

const HOUSEHOLD = "aaaaaaaa-aaaa-aaaa-aaaa-aaaaaaaaaaaa";
const ANA = "11111111-1111-1111-1111-111111111111";
const MIHAI = "22222222-2222-2222-2222-222222222222";
const VARIANT = "33333333-3333-3333-3333-333333333333";

const MEMBERS = [
  {
    household_id: HOUSEHOLD,
    user_id: ANA,
    display_name: "Ana",
    diets: [],
    allergies: [],
  },
  {
    household_id: HOUSEHOLD,
    user_id: MIHAI,
    display_name: "Mihai",
    diets: [],
    allergies: ["nuts"],
  },
];

const VARIANT_ROW = {
  id: VARIANT,
  name: "Original",
  recipe_id: "rec-1",
  recipe: { title: "Plăcintă cu spanac" },
  recipe_version: [{ version: 2, content: STORED_PIE }],
};

const SAVED = [{
  variant_id: "var-2",
  variant_name: "Fără ouă 2",
  version_id: "ver-1",
  saved_at: "2026-10-28T10:00:00+00:00",
}];

const VARIED = {
  variant_name: "Fără ouă",
  change_note: "Iaurt în loc de ouă",
  ...SPINACH_PIE,
};

const BODY = {
  variantId: VARIANT,
  version: 2,
  request: "fără ouă",
  locale: "ro",
  usePantry: false,
  today: "2026-10-28",
};

function setup(replies: Response[], ...outputs: unknown[]) {
  const mock = mockFetch([Response.json({ id: ANA }), ...replies]);
  const ai = aiDeps(...outputs);
  return {
    call: (body: unknown = BODY, method = "POST") =>
      handleRecipeVariant(
        new Request("http://localhost/recipe-variant", {
          method,
          headers: { authorization: "Bearer user-token" },
          body: method === "POST" ? JSON.stringify(body) : undefined,
        }),
        {
          supabaseUrl: "http://db.test",
          publicKey: "anon-key",
          fetch: mock.fetch,
          ai: ai.deps,
        },
      ),
    get db() {
      return mock.requests.slice(1);
    },
    ai,
  };
}

const loaded = () => [Response.json(MEMBERS), Response.json([VARIANT_ROW])];

Deno.test("saves a named variant at version 1 and leaves the source alone", async () => {
  const t = setup([...loaded(), Response.json(SAVED)], VARIED);

  const res = await t.call();
  const body = await res.json();

  assertEquals(res.status, 200);
  assertEquals(body.saved, true);
  assertEquals(body.variant.id, "var-2");
  assertEquals(
    body.variant.name,
    "Fără ouă 2",
    "the name the database gave it",
  );
  assertEquals(body.variant.version.number, 1);
  assertEquals(body.variant.version.changeNote, "Iaurt în loc de ouă");

  const { user } = messages(t.ai.requests[0]);
  assertStringIncludes(user, "Wanted: fără ouă");
  assertStringIncludes(user, '(variant "Original")');

  assertEquals(t.db.length, 3, "one write");
  assertStringIncludes(t.db[2].url, "/rpc/create_recipe_variant");
  const saved = t.db[2].body as Record<string, unknown>;
  assertEquals(saved.p_household_id, HOUSEHOLD);
  assertEquals(saved.p_recipe_id, "rec-1");
  assertEquals(saved.p_name, "Fără ouă");
});

Deno.test("a variant that breaks an allergy is not saved", async () => {
  const withNuts = {
    ...VARIED,
    ingredients: [ingredient("migdale", { allergens: ["nuts"] })],
  };
  const t = setup(loaded(), withNuts);

  const body = await (await t.call()).json();

  assertEquals(body.saved, false);
  assertEquals(body.variant, null);
  assertEquals(body.allergyConflicts[0].person, "Mihai");
  assertEquals(body.eaters.length, 2);
  assertEquals(t.db.length, 2, "nothing was written");
});

Deno.test("someone who isn't eating doesn't stop the variant", async () => {
  const withNuts = {
    ...VARIED,
    ingredients: [ingredient("migdale", { allergens: ["nuts"] })],
  };
  const t = setup([...loaded(), Response.json(SAVED)], withNuts);

  const body = await (await t.call({ ...BODY, eaters: [ANA] })).json();

  assertEquals(body.saved, true);
  assertEquals(body.eaters, [{ userId: ANA, name: "Ana" }]);
});

Deno.test("a newer version than the one on screen is a 409, before any AI call", async () => {
  const t = setup(loaded());

  const res = await t.call({ ...BODY, version: 1 });

  assertEquals(res.status, 409);
  assertEquals(await res.json(), { error: "changed" });
  assertEquals(t.ai.requests.length, 0);
});

Deno.test("a variant the household doesn't have is a 404", async () => {
  const t = setup([Response.json(MEMBERS), Response.json([])]);

  const res = await t.call();

  assertEquals(res.status, 404);
  assertEquals(t.ai.requests.length, 0);
});

Deno.test("no household is a 403", async () => {
  const res = await setup([Response.json([])]).call();
  assertEquals(res.status, 403);
});

Deno.test("a failed save is a 500 without details", async () => {
  const t = setup([
    ...loaded(),
    Response.json({ message: "internal detail" }, { status: 500 }),
  ], VARIED);

  const res = await t.call();

  assertEquals(res.status, 500);
  assertEquals(await res.json(), { error: "database" });
});

Deno.test("bad input is a 400 before the database is asked", async () => {
  for (
    const bad of [
      { ...BODY, variantId: "x&household_id=neq.1" },
      { ...BODY, version: 0 },
      { ...BODY, version: undefined },
      { ...BODY, request: "  " },
      { ...BODY, request: "x".repeat(501) },
      { ...BODY, eaters: [] },
      [],
    ]
  ) {
    const t = setup([]);
    const res = await t.call(bad);
    assertEquals(res.status, 400, JSON.stringify(bad));
    assertEquals(t.db.length, 0);
  }
});

Deno.test("only POST, and only signed in", async () => {
  assertEquals((await setup([]).call(undefined, "GET")).status, 405);
  const res = await handleRecipeVariant(
    new Request("http://localhost/recipe-variant", { method: "POST" }),
    { supabaseUrl: "http://db.test", publicKey: "anon-key" },
  );
  assertEquals(res.status, 401);
});
