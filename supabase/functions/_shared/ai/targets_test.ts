import { assertEquals } from "jsr:@std/assert@^1";
import { SETTINGS_RETRY_MS, SETTINGS_TTL_MS, targetLoader } from "./targets.ts";
import { mockFetch } from "./testing.ts";

const BACKEND = {
  SUPABASE_URL: "https://ref.supabase.co",
  SUPABASE_SECRET_KEYS: '{"default":"sb_secret_abc"}',
};
const ROUTES = {
  providers: [
    { provider: "anthropic", model: "claude-haiku-5-5", api_key: "a" },
    { provider: "openai", model: "gpt-6-luna", api_key: "o" },
    { provider: "meta", model: "muse-spark-1.3", api_key: "m" },
  ],
  tasks: { receipts: "openai" },
};

function setup(
  replies: Parameters<typeof mockFetch>[0],
  vars: Record<string, string> = {},
) {
  const mock = mockFetch(replies);
  const clock = { ms: 0 };
  const env: Record<string, string> = { ...BACKEND, ...vars };
  const load = targetLoader({
    fetch: mock.fetch,
    env: (name) => env[name],
    now: () => clock.ms,
  });
  const order = async (task: string) =>
    (await load(task)).map((target) => target.provider);
  return { load, order, clock, requests: mock.requests };
}

/** These paths log on purpose; keep the test output clean. */
async function quietly<T>(run: () => Promise<T>): Promise<T> {
  const original = console.error;
  console.error = () => {};
  try {
    return await run();
  } finally {
    console.error = original;
  }
}

Deno.test("settings: the admin's order, with a task's own provider first", async () => {
  const { load, order, requests } = setup([Response.json(ROUTES)]);
  assertEquals((await load("recipe-generate"))[0], {
    provider: "anthropic",
    model: "claude-haiku-5-5",
    apiKey: "a",
  });
  assertEquals(await order("recipe-edit"), ["anthropic", "openai", "meta"]);
  assertEquals(await order("receipt-parse"), ["openai", "anthropic", "meta"]);
  assertEquals(await order("ai-ping"), ["anthropic", "openai", "meta"]);

  assertEquals(requests.length, 1);
  assertEquals(
    requests[0].url,
    "https://ref.supabase.co/rest/v1/rpc/ai_routes",
  );
  assertEquals(requests[0].headers.get("apikey"), "sb_secret_abc");
});

Deno.test("settings: a change is picked up within a minute", async () => {
  const { order, clock, requests } = setup([
    Response.json(ROUTES),
    Response.json({ providers: [ROUTES.providers[1]], tasks: {} }),
  ]);
  await order("ai-ping");
  clock.ms = SETTINGS_TTL_MS - 1;
  assertEquals(await order("ai-ping"), ["anthropic", "openai", "meta"]);
  clock.ms = SETTINGS_TTL_MS;
  assertEquals(await order("ai-ping"), ["openai"]);
  assertEquals(requests.length, 2);
  assertEquals(SETTINGS_TTL_MS <= 60_000, true);
});

Deno.test("settings: unreadable ones fall back to the last known, then to the environment", async () => {
  await quietly(async () => {
    const known = setup([
      Response.json(ROUTES),
      new Response("down", { status: 503 }),
    ], { OPENAI_API_KEY: "env-o" });
    await known.order("ai-ping");
    known.clock.ms = SETTINGS_TTL_MS * 10;
    assertEquals(await known.order("ai-ping"), ["anthropic", "openai", "meta"]);

    const never = setup([new Response("down", { status: 503 })], {
      META_API_KEY: "env-m",
      OPENAI_API_KEY: "env-o",
    });
    assertEquals(await never.load("ai-ping"), [
      { provider: "openai", model: "gpt-6-luna", apiKey: "env-o" },
      { provider: "meta", model: "muse-spark-1.3", apiKey: "env-m" },
    ]);
  });
});

Deno.test("settings: a failed first read is tried again soon, not a minute later", async () => {
  await quietly(async () => {
    const down = () => new Response("down", { status: 503 });
    // The keys are only on the admin website: nothing else to go on.
    const bare = setup([down(), Response.json(ROUTES)]);
    assertEquals(await bare.order("ai-ping"), []);
    assertEquals(await bare.order("ai-ping"), ["anthropic", "openai", "meta"]);
    bare.clock.ms = SETTINGS_TTL_MS - 1;
    await bare.order("ai-ping");
    assertEquals(bare.requests.length, 2);

    const backed = setup([down(), Response.json(ROUTES)], {
      OPENAI_API_KEY: "env-o",
    });
    assertEquals(await backed.order("ai-ping"), ["openai"]);
    backed.clock.ms = SETTINGS_RETRY_MS - 1;
    assertEquals(await backed.order("ai-ping"), ["openai"]);
    assertEquals(backed.requests.length, 1);
    backed.clock.ms = SETTINGS_RETRY_MS;
    assertEquals(await backed.order("ai-ping"), [
      "anthropic",
      "openai",
      "meta",
    ]);
  });
});

Deno.test("settings: nothing set on the admin website uses the environment, and never Gemini", async () => {
  const { order } = setup([Response.json({ providers: [], tasks: {} })], {
    GEMINI_API_KEY: "env-g",
    ANTHROPIC_API_KEY: "env-a",
  });
  assertEquals(await order("ai-ping"), ["anthropic"]);
});

Deno.test("settings: a model outside the catalogue is skipped, and its key isn't logged", async () => {
  const logged: unknown[] = [];
  const original = console.error;
  console.error = (...args: unknown[]) => logged.push(...args);
  try {
    const { order } = setup([Response.json({
      providers: [
        {
          provider: "meta",
          model: "muse-spark-1.3-contributor",
          api_key: "sk-hidden",
        },
        ROUTES.providers[1],
      ],
      tasks: {},
    })]);
    assertEquals(await order("ai-ping"), ["openai"]);
  } finally {
    console.error = original;
  }
  assertEquals(logged.length, 1);
  assertEquals(Deno.inspect(logged).includes("sk-hidden"), false);
});

Deno.test("settings: no model chosen means the default one, no saved key the backend secret", async () => {
  await quietly(async () => {
    const { load } = setup([Response.json({
      providers: [
        { provider: "openai", model: null, api_key: null },
        { provider: "meta", model: null, api_key: null },
      ],
      tasks: {},
    })], { OPENAI_API_KEY: "env-o" });
    assertEquals(await load("ai-ping"), [
      { provider: "openai", model: "gpt-6-luna", apiKey: "env-o" },
    ]);
  });
});
