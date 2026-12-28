import {
  assertEquals,
  assertFalse,
  assertStringIncludes,
} from "jsr:@std/assert@^1";
import { mockFetch } from "../_shared/ai/testing.ts";
import {
  aiDeps,
  ingredient,
  messages,
  SPINACH_PIE,
  STORED_PIE,
} from "../_shared/ai/tasks/recipe-fixtures.ts";
import { handleMealPlan } from "./handler.ts";

const HOUSEHOLD = "aaaaaaaa-aaaa-aaaa-aaaa-aaaaaaaaaaaa";
const ANA = "11111111-1111-1111-1111-111111111111";
const MIHAI = "22222222-2222-2222-2222-222222222222";
const SOUP = "33333333-3333-3333-3333-333333333333";
const NUT_CAKE = "44444444-4444-4444-4444-444444444444";
const LUNCH = "55555555-5555-5555-5555-555555555555";
const DINNER = "66666666-6666-6666-6666-666666666666";

const MEMBERS = [
  {
    household_id: HOUSEHOLD,
    user_id: ANA,
    display_name: "Ana",
    diets: ["vegetarian"],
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

const content = (...names: string[]) => ({
  servings: 4,
  total_minutes: 30,
  ingredients: names.map((name) => ({
    name,
    quantity: 1,
    unit: "pc",
    allergens: [],
    product_id: null,
  })),
  steps: ["Fierbe."],
});

const SAVED = [
  {
    id: SOUP,
    name: "Fără ouă",
    is_favourite: true,
    recipe: { title: "Ciorbă" },
    recipe_version: [{ content: content("morcovi") }],
  },
  {
    id: NUT_CAKE,
    name: "Original",
    is_favourite: false,
    recipe: { title: "Tort" },
    recipe_version: [{ content: content("nuci") }],
  },
];

const PLAN = [
  {
    id: LUNCH,
    planned_on: "2026-10-30",
    meal: "lunch",
    cooked_at: null,
    recipe_variant: {
      id: "var-pilaf",
      recipe: { title: "Pilaf" },
      recipe_version: [{ content: content("orez") }],
    },
  },
  {
    id: DINNER,
    planned_on: "2026-10-30",
    meal: "dinner",
    cooked_at: "2026-10-30T18:00:00+00:00",
    recipe_variant: {
      id: "var-pie",
      recipe: { title: "Plăcintă" },
      recipe_version: [{ content: STORED_PIE }],
    },
  },
];

const newMeal = (meal: string, recipe: Record<string, unknown> = {}) => ({
  meal,
  uses_pantry: [],
  recipe: { title: "Omletă", cover: 2, ...SPINACH_PIE, ...recipe },
});
const output = (...days: unknown[]) => ({ days, missing: [] });

const BODY = {
  meals: [
    { date: "2026-10-31", meal: "dinner", replaces: null },
    { date: "2026-10-31", meal: "lunch", replaces: null },
  ],
  locale: "ro",
  preferFavourites: true,
  usePantry: false,
  today: "2026-10-28",
};
const OUTPUT = output({
  date: "2026-10-31",
  meals: [
    { meal: "lunch", uses_pantry: [], saved_recipe_ref: "r1" },
    newMeal("dinner"),
  ],
});

const row = (meal: string, planned = true) => ({
  planned_on: "2026-10-31",
  meal,
  planned,
  entry_id: planned ? `entry-${meal}` : null,
  variant_id: planned ? `var-${meal}` : null,
});

function setup(replies: Response[], ...outputs: unknown[]) {
  const mock = mockFetch([Response.json({ id: ANA }), ...replies]);
  const ai = aiDeps(...outputs);
  return {
    call: (body: unknown = BODY, method = "POST") =>
      handleMealPlan(
        new Request("http://localhost/meal-plan", {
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

const loaded = (plan: unknown[] = PLAN) => [
  Response.json(MEMBERS),
  Response.json(plan),
  Response.json(SAVED),
];

Deno.test("plans the asked meals with a saved and a new recipe, for everyone eating", async () => {
  const t = setup([
    ...loaded(),
    Response.json([row("lunch"), row("dinner")]),
  ], OUTPUT);

  const res = await t.call();
  const text = await res.text();
  const body = JSON.parse(text);

  assertEquals(res.status, 200);
  assertEquals(body.planned, [
    {
      date: "2026-10-31",
      meal: "lunch",
      entryId: "entry-lunch",
      variantId: "var-lunch",
    },
    {
      date: "2026-10-31",
      meal: "dinner",
      entryId: "entry-dinner",
      variantId: "var-dinner",
    },
  ]);
  assertEquals([body.kept, body.blocked], [[], []]);
  assertEquals(body.eaters.length, 2);
  assertFalse(/provider|model|spark/i.test(text), "the app isn't told who");

  const { user } = messages(t.ai.requests[0]);
  assertStringIncludes(user, "- Saturday 2026-10-31: lunch, dinner");
  assertStringIncludes(user, "Servings per meal: 2");
  assertStringIncludes(
    user,
    "[r1] Ciorbă (Fără ouă), favourite: morcovi",
    "a variant is named",
  );
  assertFalse(user.includes("Tort"), "Mihai is allergic to nuts");
  assertStringIncludes(user, "Friday 2026-10-30 lunch: Pilaf (orez)");
  assertStringIncludes(
    user,
    "2026-10-30 dinner: Plăcintă\n",
    "cooked already, so it needs nothing",
  );

  assertStringIncludes(t.db[3].url, "/rpc/plan_meals");
  const saved = t.db[3].body as {
    p_household_id: string;
    meals: Record<string, unknown>[];
  };
  assertEquals(saved.p_household_id, HOUSEHOLD);
  assertEquals(saved.meals[0], {
    planned_on: "2026-10-31",
    meal: "lunch",
    servings: 2,
    eaters: null,
    replaces: null,
    variant_id: SOUP,
  });
  assertEquals(saved.meals[1].title, "Omletă");
  assertEquals(saved.meals[1].cover_colour, 2);
});

Deno.test("planning one meal again names the old dish as not wanted and touches only that meal", async () => {
  const again = {
    ...BODY,
    meals: [{ date: "2026-10-30", meal: "dinner", replaces: DINNER }],
    eaters: [ANA],
  };
  const t = setup(
    [...loaded(), Response.json([row("dinner")])],
    output({ date: "2026-10-30", meals: [newMeal("dinner")] }),
  );

  await t.call(again);

  const { user } = messages(t.ai.requests[0]);
  assertStringIncludes(user, "Not wanted: Plăcintă");
  assertStringIncludes(user, "2026-10-30 lunch: Pilaf (orez)");
  const { meals } = t.db[3].body as { meals: Record<string, unknown>[] };
  assertEquals(meals.length, 1);
  assertEquals(meals[0].replaces, DINNER);
  assertEquals(meals[0].eaters, [ANA]);
  assertEquals(meals[0].servings, 1);
});

Deno.test("a meal that breaks an allergy isn't saved, the others are", async () => {
  const t = setup(
    [...loaded(), Response.json([row("lunch")])],
    output({
      date: "2026-10-31",
      meals: [
        newMeal("lunch"),
        newMeal("dinner", {
          title: "Prăjitură",
          ingredients: [ingredient("migdale", { allergens: ["nuts"] })],
        }),
      ],
    }),
  );

  const body = await (await t.call()).json();

  const { meals } = t.db[3].body as { meals: { meal: string }[] };
  assertEquals(meals.map((m) => m.meal), ["lunch"]);
  assertEquals(body.planned.length, 1);
  assertEquals(body.blocked.length, 1);
  assertEquals(body.blocked[0].title, "Prăjitură");
  assertEquals(body.blocked[0].allergyConflicts[0].person, "Mihai");
});

Deno.test("nothing is saved when every meal breaks an allergy", async () => {
  const nuts = {
    ingredients: [ingredient("migdale", { allergens: ["nuts"] })],
  };
  const t = setup(
    loaded(),
    output({
      date: "2026-10-31",
      meals: [newMeal("lunch", nuts), newMeal("dinner", nuts)],
    }),
  );
  const body = await (await t.call()).json();
  assertEquals([body.planned.length, body.blocked.length], [0, 2]);
  assertEquals(t.db.length, 3);
});

Deno.test("a meal someone changed before or while planning is kept", async () => {
  const before = setup([Response.json(MEMBERS), Response.json(PLAN)]);
  const body = await (await before.call({
    ...BODY,
    meals: [{ date: "2026-10-30", meal: "dinner", replaces: SOUP }],
  })).json();
  assertEquals(body.kept, [{ date: "2026-10-30", meal: "dinner" }]);
  assertEquals(before.ai.requests.length, 0, "no AI call for it");

  const during = setup([
    ...loaded(),
    Response.json([row("lunch"), row("dinner", false)]),
  ], OUTPUT);
  const later = await (await during.call()).json();
  assertEquals(later.planned.length, 1);
  assertEquals(later.kept, [{ date: "2026-10-31", meal: "dinner" }]);
});

Deno.test("no household is a 403, a failed save a 500 without details", async () => {
  assertEquals((await setup([Response.json([])]).call()).status, 403);
  const t = setup([
    ...loaded(),
    Response.json({ message: "internal" }, { status: 500 }),
  ], OUTPUT);
  const res = await t.call();
  assertEquals([res.status, await res.json()], [500, { error: "database" }]);
});

Deno.test("bad input is a 400 before the database is asked", async () => {
  const [slot] = BODY.meals;
  for (
    const bad of [
      { ...BODY, meals: [] },
      { ...BODY, meals: undefined },
      { ...BODY, meals: [{ ...slot, date: "31.10.2026" }] },
      { ...BODY, meals: [{ ...slot, meal: "brunch" }] },
      { ...BODY, meals: [{ ...slot, replaces: "x" }] },
      { ...BODY, meals: [{ date: slot.date, meal: slot.meal }] },
      { ...BODY, meals: [slot, slot] },
      { ...BODY, meals: [null] },
      { ...BODY, preferFavourites: "yes" },
      { ...BODY, request: "x".repeat(501) },
      { ...BODY, eaters: [] },
    ]
  ) {
    const t = setup([]);
    assertEquals((await t.call(bad)).status, 400, JSON.stringify(bad));
    assertEquals(t.db.length, 0);
  }
});

Deno.test("only POST, and only signed in", async () => {
  assertEquals((await setup([]).call(undefined, "GET")).status, 405);
  const res = await handleMealPlan(
    new Request("http://localhost/meal-plan", { method: "POST" }),
    { supabaseUrl: "http://db.test", publicKey: "anon-key" },
  );
  assertEquals(res.status, 401);
});
