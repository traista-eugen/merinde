import { assert, assertEquals } from "jsr:@std/assert@^1";
import type { Provider } from "../_shared/ai/mod.ts";
import { completion, memorySink, message } from "../_shared/ai/testing.ts";
import { type AdminAiDeps, handleAdminAi } from "./handler.ts";
import type { StoredState } from "./store.ts";

const ORIGIN = "https://admin.example.test";
const ADMIN = "eeeeeeee-eeee-4eee-8eee-eeeeeeeeeeee";
const OWNER = "11111111-1111-4111-8111-111111111111";
const NEW_KEY = "test-new-key-0123456789-WXYZ";
const SAVED_KEY = "test-saved-key-0123456789-7Q4A";

function token(sub: string, aal: string): string {
  const part = (value: unknown) =>
    btoa(JSON.stringify(value)).replaceAll("=", "").replaceAll("+", "-")
      .replaceAll("/", "_");
  return `${part({ alg: "ES256" })}.${part({ sub, aal })}.c2ln`;
}

function provider(overrides = {}) {
  return {
    model: null,
    key_last4: null,
    key_saved_at: null,
    key_saved_by: null,
    key_test: null,
    sample_test: null,
    ...overrides,
  };
}

function storedState(): StoredState {
  return {
    order: ["anthropic", "openai"],
    providers: {
      anthropic: provider({ key_last4: "7Q4A" }),
      openai: provider({ key_last4: "9KD2", model: "gpt-6-luna" }),
      gemini: provider({ key_last4: "GGGG" }),
      meta: provider(),
    },
    tasks: { receipts: "openai" },
    month_start: "2026-12-01T00:00:00+02:00",
    usage: [{
      provider: "anthropic",
      model: "claude-haiku-5-5",
      calls: 10,
      failed: 1,
      total_ms: 40_000,
      timed_calls: 10,
      prompt_tokens: 2_000_000,
      completion_tokens: 1_000_000,
    }],
    history: [],
  };
}

/** A Supabase and AI providers in memory. `ai` answers every provider call. */
function setup(options: {
  ai?: () => Response;
  rpcError?: { code: string; message: string };
  /** From this read of the settings on, reading them fails. */
  stateFailsFrom?: number;
  env?: Record<string, string>;
} = {}) {
  const calls: { name: string; args: Record<string, unknown> }[] = [];
  const aiCalls: { url: string; headers: Headers }[] = [];
  const state = storedState();
  let stateReads = 0;
  const env: Record<string, string> = {
    SUPABASE_URL: "https://ref.supabase.co",
    SUPABASE_SECRET_KEYS: '{"default":"sb_secret_backend"}',
    ...options.env,
  };
  const deps: AdminAiDeps = {
    supabaseUrl: "https://ref.supabase.co",
    publicKey: "sb_publishable_x",
    adminOrigin: ORIGIN,
    env: (name) => env[name],
    fetch: ((input: string, init: RequestInit = {}) => {
      const url = String(input);
      const headers = new Headers(init.headers);
      if (url.endsWith("/auth/v1/user")) {
        const jwt = headers.get("authorization")!.slice(7).split(".")[1];
        if (!jwt) return Promise.resolve(new Response("", { status: 401 }));
        const id = JSON.parse(atob(jwt)).sub;
        return Promise.resolve(Response.json({ id }));
      }
      const name = url.split("/rpc/")[1];
      const { actor, ...args } = JSON.parse(String(init.body));
      assertEquals(headers.get("apikey"), "sb_secret_backend");
      if (name === "is_app_admin") {
        return Promise.resolve(Response.json(actor === ADMIN));
      }
      assertEquals(actor, ADMIN);
      if (name === "ai_admin_state") {
        if (++stateReads >= (options.stateFailsFrom ?? Infinity)) {
          return Promise.resolve(new Response("down", { status: 503 }));
        }
        return Promise.resolve(Response.json(state));
      }
      if (name === "ai_provider_key") {
        const row = state.providers[args.provider_name as Provider];
        return Promise.resolve(
          Response.json(row.key_last4 ? SAVED_KEY : null),
        );
      }
      calls.push({ name, args });
      if (options.rpcError) {
        return Promise.resolve(Response.json(options.rpcError, {
          status: options.rpcError.code === "PT409" ? 409 : 400,
        }));
      }
      return Promise.resolve(new Response(null, { status: 204 }));
    }) as typeof fetch,
    ai: {
      usageSink: memorySink().sink,
      fetch: ((input: string, init: RequestInit = {}) => {
        aiCalls.push({
          url: String(input),
          headers: new Headers(init.headers),
        });
        const reply = options.ai?.();
        if (reply) return Promise.resolve(reply);
        const ok = JSON.stringify({ ok: true });
        return Promise.resolve(
          String(input).includes("anthropic") ? message(ok) : completion(ok),
        );
      }) as typeof fetch,
    },
  };
  return { deps, calls, aiCalls, state };
}

function request(
  body: unknown,
  options: { user?: string; aal?: string; origin?: string | null } = {},
): Request {
  const headers = new Headers({ "Content-Type": "application/json" });
  if (options.user !== "") {
    headers.set(
      "Authorization",
      `Bearer ${token(options.user ?? ADMIN, options.aal ?? "aal2")}`,
    );
  }
  const origin = options.origin === undefined ? ORIGIN : options.origin;
  if (origin) headers.set("Origin", origin);
  return new Request("https://ref.supabase.co/functions/v1/admin-ai", {
    method: "POST",
    headers,
    body: typeof body === "string" ? body : JSON.stringify(body),
  });
}

async function send(
  deps: AdminAiDeps,
  body: unknown,
  options?: Parameters<typeof request>[1],
) {
  const res = await handleAdminAi(request(body, options), deps);
  return { status: res.status, body: await res.json(), headers: res.headers };
}

// --- Who gets in ---

Deno.test("refused: signed out, a household owner, and an admin without the second step", async () => {
  const { deps, calls, aiCalls } = setup();
  const save = { action: "save_key", provider: "openai", key: NEW_KEY };
  for (const body of [{ action: "state" }, save]) {
    const signedOut = await send(deps, body, { user: "" });
    assertEquals([signedOut.status, signedOut.body], [401, {
      error: "unauthorized",
    }]);
    const owner = await send(deps, body, { user: OWNER });
    assertEquals([owner.status, owner.body], [403, { error: "not_admin" }]);
    const oneStep = await send(deps, body, { aal: "aal1" });
    assertEquals([oneStep.status, oneStep.body], [403, {
      error: "second_step_needed",
    }]);
  }
  assertEquals([calls.length, aiCalls.length], [0, 0]);
});

Deno.test("browsers: only the admin address, and none when it isn't set", async () => {
  const { deps } = setup();
  const good = await send(deps, { action: "state" });
  assertEquals(good.status, 200);
  assertEquals(good.headers.get("access-control-allow-origin"), ORIGIN);
  assertEquals(good.headers.get("cache-control"), "no-store");

  for (
    const [origin, adminOrigin] of [
      ["https://evil.example", ORIGIN],
      ["null", ORIGIN],
      [ORIGIN, undefined],
    ]
  ) {
    const res = await send({ ...deps, adminOrigin }, { action: "state" }, {
      origin,
    });
    assertEquals([res.status, res.body], [403, { error: "wrong_origin" }]);
    assertEquals(res.headers.get("access-control-allow-origin"), null);
  }

  const preflight = await handleAdminAi(
    new Request("https://x.test", {
      method: "OPTIONS",
      headers: { Origin: ORIGIN },
    }),
    deps,
  );
  assertEquals(preflight.status, 204);
  assertEquals(preflight.headers.get("access-control-allow-origin"), ORIGIN);
});

// --- State ---

Deno.test("state: names, prices and estimated cost; a backend secret shows only that it exists", async () => {
  const { deps } = setup({ env: { META_API_KEY: "test-env-key-meta" } });
  const { body } = await send(deps, { action: "state" });

  assertEquals(body.state.order, ["anthropic", "openai"]);
  const byId = Object.fromEntries(
    body.state.providers.map((p: { id: string }) => [p.id, p]),
  );
  assertEquals(byId.anthropic.model, "claude-haiku-5-5");
  assertEquals(byId.anthropic.key.last4, "7Q4A");
  assertEquals(byId.meta.key, { source: "secret" });
  assertEquals(body.state.usage, [{
    provider: "anthropic",
    calls: 10,
    failed: 1,
    total_ms: 40_000,
    timed_calls: 10,
    cost_usd: 0.7,
  }]);
  const text = JSON.stringify(body);
  assertEquals(text.includes("test-env-key-meta"), false);
  assertEquals(text.includes(SAVED_KEY), false);
  assertEquals(/contributor/i.test(text), false);
});

// --- Keys ---

Deno.test("save_key: tested with one call, saved, and the provider turned on", async () => {
  const { deps, calls, aiCalls } = setup();
  const res = await send(deps, {
    action: "save_key",
    provider: "meta",
    key: ` ${NEW_KEY}\n`,
  });
  assertEquals(res.status, 200);
  assertEquals(aiCalls.length, 1);
  assertEquals(aiCalls[0].headers.get("authorization"), `Bearer ${NEW_KEY}`);
  assertEquals(calls.map((c) => c.name), ["ai_save_key"]);
  assertEquals(calls[0].args.turn_on, true);
  assertEquals(calls[0].args.new_key, NEW_KEY);
  assertEquals((calls[0].args.test as { ok: boolean }).ok, true);
  assertEquals(JSON.stringify(res.body).includes(NEW_KEY), false);
});

Deno.test("save_key: a Gemini key doesn't turn Gemini on", async () => {
  const { deps, calls } = setup();
  await send(deps, { action: "save_key", provider: "gemini", key: NEW_KEY });
  assertEquals(calls.map((c) => [c.name, c.args.turn_on]), [
    ["ai_save_key", false],
  ]);
});

Deno.test("save_key: a key that fails isn't saved, and the page learns why", async () => {
  const reasons: [Response, string][] = [
    [new Response("bad", { status: 401 }), "key_refused"],
    [new Response("not allowed", { status: 403 }), "no_access"],
    [new Response("API key not valid", { status: 400 }), "key_refused"],
    [
      new Response("Your credit balance is too low", { status: 400 }),
      "no_credit",
    ],
    [new Response("insufficient_quota", { status: 429 }), "no_credit"],
    [new Response("slow down", { status: 429 }), "rate_limited"],
    [new Response("no such model", { status: 404 }), "model_unavailable"],
    [new Response("oops", { status: 503 }), "unreachable"],
    [new Response("what?", { status: 400 }), "rejected"],
  ];
  for (const [reply, reason] of reasons) {
    const { deps, calls } = setup({ ai: () => reply });
    const res = await send(deps, {
      action: "save_key",
      provider: "openai",
      key: NEW_KEY,
    });
    assertEquals([res.status, res.body], [422, {
      error: "key_test_failed",
      reason,
    }]);
    assertEquals(calls.length, 0);
  }
});

Deno.test("save_key: an odd answer still proves the key, without a second call", async () => {
  const { deps, calls, aiCalls } = setup({ ai: () => completion("hm") });
  const res = await send(deps, {
    action: "save_key",
    provider: "openai",
    key: NEW_KEY,
  });
  assertEquals([res.status, aiCalls.length, calls.length], [200, 1, 1]);
});

Deno.test("save_key: something that isn't a key is refused before any call", async () => {
  for (const key of ["", "short", "has a space in the middle", 5, null]) {
    const { deps, aiCalls } = setup();
    const res = await send(deps, { action: "save_key", provider: "meta", key });
    assertEquals(res.body, { error: "bad_key_format" });
    assertEquals(aiCalls.length, 0);
  }
});

Deno.test("keys: never in an answer or a log, whatever goes wrong", async () => {
  const logged: unknown[] = [];
  const original = {
    log: console.log,
    warn: console.warn,
    error: console.error,
  };
  console.log = console.warn = console.error = (...args: unknown[]) => {
    logged.push(...args);
  };
  const answers: unknown[] = [];
  try {
    const save = { action: "save_key", provider: "openai", key: NEW_KEY };
    for (const status of [200, 400, 401, 429, 500]) {
      const { deps } = setup({
        ai: () => new Response(`Incorrect API key: ${NEW_KEY}`, { status }),
      });
      answers.push(await send(deps, save));
    }
    for (const code of ["XX000", "22023", "PT409", "42501"]) {
      const { deps } = setup({ rpcError: { code, message: "refused" } });
      answers.push(await send(deps, save));
    }
    const leaky = setup({ rpcError: { code: "XX000", message: NEW_KEY } });
    const res = await send(leaky.deps, save);
    assertEquals([res.status, res.body], [500, { error: "internal" }]);
    answers.push(res, await send(leaky.deps, `{"key": "${NEW_KEY}"`));
  } finally {
    Object.assign(console, original);
  }
  const seen = Deno.inspect([logged, answers], {
    depth: 20,
    strAbbreviateSize: 1_000_000,
  });
  assertEquals(seen.includes(NEW_KEY), false);
  assertEquals(seen.includes(SAVED_KEY), false);
  assert(logged.length > 0);
});

// --- Order, models, tasks ---

Deno.test("set_order: a new primary is tested first, unless it just passed", async () => {
  const swap = {
    action: "set_order",
    expected: ["anthropic", "openai"],
    order: ["openai", "anthropic"],
  };
  const tested = setup();
  assertEquals((await send(tested.deps, swap)).status, 200);
  assertEquals(tested.aiCalls.length, 1);
  assertEquals(tested.calls.map((c) => c.name), [
    "ai_save_test",
    "ai_set_order",
  ]);

  const fresh = setup();
  fresh.state.providers.openai.key_test = {
    ok: true,
    at: new Date().toISOString(),
    ms: 900,
    model: "gpt-6-luna",
    error: null,
  };
  await send(fresh.deps, swap);
  assertEquals(fresh.aiCalls.length, 0);
  assertEquals(fresh.calls.map((c) => c.name), ["ai_set_order"]);

  const broken = setup({ ai: () => new Response("", { status: 401 }) });
  const res = await send(broken.deps, swap);
  assertEquals([res.status, res.body.reason], [422, "key_refused"]);
  assertEquals(broken.calls.map((c) => c.name), ["ai_save_test"]);
});

Deno.test("set_order: a provider without any key can't be turned on; one with a backend secret can", async () => {
  const add = {
    action: "set_order",
    expected: ["anthropic", "openai"],
    order: ["anthropic", "openai", "meta"],
  };
  const without = setup();
  assertEquals((await send(without.deps, add)).body, { error: "no_key" });
  assertEquals(without.calls.length, 0);

  const secret = setup({ env: { META_API_KEY: "test-env-key-meta" } });
  assertEquals((await send(secret.deps, add)).status, 200);
  assertEquals(
    secret.aiCalls[0].headers.get("authorization"),
    "Bearer test-env-key-meta",
  );
});

Deno.test("set_order: Gemini needs the age rule confirmed", async () => {
  const add = {
    action: "set_order",
    expected: ["anthropic", "openai"],
    order: ["anthropic", "openai", "gemini"],
  };
  const { deps, calls } = setup();
  assertEquals((await send(deps, add)).body, { error: "age_rule" });
  assertEquals(calls.length, 0);
  const res = await send(deps, { ...add, age_rule_settled: true });
  assertEquals(res.status, 200);
  assertEquals(calls.at(-1)?.name, "ai_set_order");
});

Deno.test("set_model: only listed models, never the contributor tier", async () => {
  const { deps, calls } = setup();
  for (
    const [id, model] of [
      ["meta", "muse-spark-1.3-contributor"],
      ["openai", "claude-haiku-5-5"],
      ["openai", undefined],
    ]
  ) {
    const res = await send(deps, { action: "set_model", provider: id, model });
    assertEquals(res.body, { error: "unknown_model" });
  }
  assertEquals(calls.length, 0);
  await send(deps, {
    action: "set_model",
    provider: "openai",
    model: "gpt-6.1-terra",
  });
  assertEquals(calls.map((c) => c.name), ["ai_save_test", "ai_set_model"]);
});

Deno.test("set_task: a provider or null for a known task", async () => {
  const { deps, calls } = setup();
  const task = { action: "set_task", task: "receipts", provider: null };
  assertEquals((await send(deps, task)).status, 200);
  assertEquals(calls, [{
    name: "ai_set_task_provider",
    args: { task_name: "receipts", provider_name: null },
  }]);
  for (const bad of ["toString", "poems", undefined]) {
    const res = await send(deps, { ...task, task: bad });
    assertEquals(res.body, { error: "unknown_task" });
  }
});

Deno.test("changes refused by the database: 409 for a stale page, 400 for the rest", async () => {
  const off = {
    action: "set_order",
    expected: ["anthropic", "openai"],
    order: ["anthropic"],
  };
  const stale = setup({ rpcError: { code: "PT409", message: "x" } });
  const conflict = await send(stale.deps, off);
  assertEquals([conflict.status, conflict.body], [409, { error: "conflict" }]);
  const refused = setup({ rpcError: { code: "22023", message: "why" } });
  const res = await send(refused.deps, {
    action: "remove_key",
    provider: "openai",
  });
  assertEquals([res.status, res.body], [400, {
    error: "not_possible",
    message: "why",
  }]);
});

Deno.test("a change that was saved never answers as if it might not be", async () => {
  const original = console.error;
  console.error = () => {};
  try {
    const { deps, calls } = setup({ stateFailsFrom: 2 });
    const res = await send(deps, {
      action: "save_key",
      provider: "meta",
      key: NEW_KEY,
    });
    assertEquals(calls.map((c) => c.name), ["ai_save_key"]);
    assertEquals([res.status, res.body], [502, { error: "saved_not_read" }]);

    const reading = setup({ stateFailsFrom: 1 });
    const failed = await send(reading.deps, { action: "state" });
    assertEquals([failed.status, failed.body], [500, { error: "internal" }]);
  } finally {
    console.error = original;
  }
});

Deno.test("bad requests: unknown actions, providers and bodies", async () => {
  const { deps } = setup();
  for (
    const [body, error] of [
      [{ action: "drop" }, "unknown_action"],
      [{ action: "remove_key", provider: "mistral" }, "unknown_provider"],
      [{ action: "set_order", order: "openai" }, "bad_request"],
      ["[]", "bad_request"],
      ["{", "bad_request"],
    ] as const
  ) {
    const res = await send(deps, body);
    assertEquals([res.status, res.body], [400, { error }]);
  }
  assertEquals((await send(deps, "x".repeat(20_000))).status, 413);
});

Deno.test("test_samples: runs each task on that provider only and saves the outcome", async () => {
  const { deps, calls, aiCalls } = setup();
  const res = await send(deps, { action: "test_samples", provider: "openai" });
  assertEquals(res.status, 200);
  assert(aiCalls.every((call) => call.url.includes("api.openai.com")));
  assertEquals(calls.map((c) => c.name), ["ai_save_test"]);
  const saved = calls[0].args.new_sample_test as {
    model: string;
    results: { name: string; ok: boolean; note: string }[];
  };
  assertEquals(saved.model, "gpt-6-luna");
  // The fake provider answers {"ok": true} to everything.
  assertEquals(
    saved.results.map((r) => [r.name, r.ok, r.note]),
    ["Recipe", "3-day plan", "Pantry text", "Receipt", "Label"].map((
      name,
    ) => [name, false, "wrong answer format"]),
  );
});
