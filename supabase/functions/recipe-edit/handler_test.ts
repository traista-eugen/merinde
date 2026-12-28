import { assertEquals, assertStringIncludes } from "jsr:@std/assert@^1";
import { mockFetch } from "../_shared/ai/testing.ts";
import {
  aiDeps,
  ingredient,
  messages,
  SPINACH_PIE,
  STORED_PIE,
} from "../_shared/ai/tasks/recipe-fixtures.ts";
import { changesBetween, handleRecipeEdit } from "./handler.ts";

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
  id: "ver-3",
  version: 3,
  created_at: "2026-10-28T10:00:00+00:00",
}];

const EDITED = { change_note: "Mai puține ouă", ...SPINACH_PIE };

const BODY = {
  variantId: VARIANT,
  version: 2,
  change: "mai puține ouă",
  locale: "ro",
  usePantry: false,
  today: "2026-10-28",
};

function setup(replies: Response[], ...outputs: unknown[]) {
  const mock = mockFetch([Response.json({ id: ANA }), ...replies]);
  const ai = aiDeps(...outputs);
  return {
    call: (body: unknown = BODY, method = "POST") =>
      handleRecipeEdit(
        new Request("http://localhost/recipe-edit", {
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

Deno.test("saves the change as the variant's next version and says what changed", async () => {
  const t = setup([...loaded(), Response.json(SAVED, { status: 201 })], EDITED);

  const res = await t.call();
  const body = await res.json();

  assertEquals(res.status, 200);
  assertEquals(body.saved, true);
  assertEquals(body.version.number, 3);
  assertEquals(body.version.changeNote, "Mai puține ouă");
  assertEquals(body.version.createdBy, ANA);
  // spanac and ouă are as they were; the other three ingredients are new.
  assertEquals(body.changes, { ingredients: [2, 3, 4], steps: [0, 1] });

  const { user } = messages(t.ai.requests[0]);
  assertStringIncludes(user, "Change: mai puține ouă");
  assertStringIncludes(user, '"name":"telemea"');

  assertStringIncludes(t.db[1].url, `id=eq.${VARIANT}`);
  assertStringIncludes(t.db[1].url, `household_id=eq.${HOUSEHOLD}`);
  const saved = t.db[2].body as Record<string, unknown>;
  assertEquals(saved.version, 3);
  assertEquals(saved.recipe_variant_id, VARIANT);
  assertEquals(saved.household_id, HOUSEHOLD);
  assertEquals(saved.change_note, "Mai puține ouă");
  assertEquals(t.db[2].headers.get("authorization"), "Bearer user-token");
});

Deno.test("a change that breaks an allergy is not saved", async () => {
  const withNuts = {
    ...EDITED,
    ingredients: [ingredient("migdale", { allergens: ["nuts"] })],
  };
  const t = setup(loaded(), withNuts);

  const body = await (await t.call()).json();

  assertEquals(body.saved, false);
  assertEquals(body.version, null);
  assertEquals(body.allergyConflicts[0].person, "Mihai");
  assertEquals(body.eaters.length, 2);
  assertEquals(t.db.length, 2, "nothing was written");
});

Deno.test("someone who isn't eating doesn't stop the change", async () => {
  const withNuts = {
    ...EDITED,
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

Deno.test("of two edits at once, the second gets a 409", async () => {
  const t = setup([
    ...loaded(),
    Response.json({ code: "23505" }, { status: 409 }),
  ], EDITED);

  const res = await t.call();

  assertEquals(res.status, 409);
  assertEquals(await res.json(), { error: "changed" });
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
  ], EDITED);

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
      { ...BODY, change: "  " },
      { ...BODY, change: "x".repeat(501) },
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
  const res = await handleRecipeEdit(
    new Request("http://localhost/recipe-edit", { method: "POST" }),
    { supabaseUrl: "http://db.test", publicKey: "anon-key" },
  );
  assertEquals(res.status, 401);
});

Deno.test("changesBetween ignores what only moved, and spelling of case or accents", () => {
  const before = {
    ...STORED_PIE,
    steps: ["Spală spanacul.", "Amestecă totul.", "Coace 40 de minute."],
  };
  const after = {
    ...STORED_PIE,
    ingredients: [
      { ...STORED_PIE.ingredients[1] },
      { ...STORED_PIE.ingredients[0], name: "Spanac", quantity: 300 },
    ],
    steps: ["Amesteca totul", "Coace 25 de minute.", "Coace 25 de minute."],
  };
  assertEquals(changesBetween(before, after), {
    ingredients: [1],
    steps: [1, 2],
  });
  assertEquals(changesBetween(before, before), { ingredients: [], steps: [] });
});
