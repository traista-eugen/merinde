import { assert, assertEquals, assertRejects } from "jsr:@std/assert@^1";
import {
  CATALOGUE,
  TASK_GROUPS,
} from "../supabase/functions/_shared/ai/models.ts";
import {
  change,
  errorText,
  price,
  seconds,
  TASKS,
  usageRows,
  when,
} from "./site/format.js";
import { createApi } from "./site/api.js";
import { AuthError, createSession, IDLE_LIMIT_MS } from "./site/session.js";

const PROVIDERS = Object.entries(CATALOGUE).map(([id, p]) => ({ id, ...p }));

// --- Words ---

Deno.test("tasks: the page and the gateway have the same ones", () => {
  assertEquals(Object.keys(TASKS), Object.keys(TASK_GROUPS));
});

Deno.test("format: prices, durations and dates", () => {
  assertEquals(
    price({ input: 0.1, output: 0.5 }),
    "$0.10 in / $0.50 out per 1M tokens",
  );
  assertEquals(
    price({ input: 2, output: 10 }),
    "$2 in / $10 out per 1M tokens",
  );
  assertEquals([seconds(840), seconds(12_400)], ["0.8 s", "12 s"]);
  const now = new Date("2026-12-27T18:00:00Z");
  const at = (iso: string) => when(iso, now, "Europe/Bucharest");
  assertEquals(at("2026-12-27T17:59:30Z"), "just now");
  assertEquals(at("2026-12-27T07:05:00Z"), "today, 09:05");
  assertEquals(at("2026-10-30T16:40:00Z"), "30 Oct, 18:40");
  assertEquals(at("2025-10-30T16:40:00Z"), "30 Oct 2025, 18:40");
});

Deno.test("history: one clear line per kind of change", () => {
  const line = (
    action: string,
    subject: string,
    from_value: string | null,
    to_value: string | null,
  ) => change({ action, subject, from_value, to_value }, PROVIDERS);
  assertEquals([
    line("primary", "anthropic", "openai", "anthropic"),
    line("primary", "openai", null, "openai"),
    line("order", "openai", "openai,meta,anthropic", "openai,anthropic,meta"),
    line("turned_on", "meta", null, "meta"),
    line("turned_off", "meta", "meta", null),
    line("model", "openai", "gpt-6-luna", "gpt-6.1-terra"),
    line("model", "openai", null, "gpt-6.1-terra"),
    line("task", "receipts", null, "openai"),
    line("task", "receipts", "openai", null),
    line("key_added", "anthropic", null, "7Q4A"),
    line("key_replaced", "openai", "AAAA", "9KD2"),
    line("key_removed", "meta", "AAAA", null),
  ], [
    "Primary: OpenAI → Anthropic",
    "Primary: OpenAI",
    "Order: OpenAI, Anthropic, Meta",
    "Meta turned on as a backup",
    "Meta turned off",
    "OpenAI: GPT-6 Luna → GPT-6.1 Terra",
    "OpenAI uses GPT-6.1 Terra",
    "Receipts: primary → OpenAI",
    "Receipts: OpenAI → primary",
    "Anthropic key added, ending 7Q4A",
    "OpenAI key replaced, now ending 9KD2",
    "Meta key removed",
  ]);
});

Deno.test("usage: a row per provider and a total", () => {
  const rows = usageRows([
    {
      provider: "anthropic",
      calls: 5210,
      failed: 14,
      total_ms: 20_000,
      timed_calls: 5,
      cost_usd: 8.9,
    },
    {
      provider: "openai",
      calls: 2,
      failed: 1,
      total_ms: 0,
      timed_calls: 0,
      cost_usd: 0.004,
    },
  ], PROVIDERS);
  assertEquals(rows.map(Object.values), [
    ["Anthropic", "5,210", "14", "4.0 s", "$8.90"],
    ["OpenAI", "2", "1", "–", "under $0.01"],
    ["Total", "5,212", "15", "4.0 s", "$8.90"],
  ]);
  assertEquals(usageRows([], PROVIDERS), []);
});

Deno.test("errors: a sentence with the provider's name, and one for anything unknown", () => {
  const refused = { error: "key_test_failed", reason: "key_refused" };
  assert(errorText(refused, "OpenAI").startsWith("OpenAI refused this key."));
  assertEquals(
    errorText({ error: "???" }, "OpenAI"),
    "That didn't work. Nothing was changed.",
  );
});

Deno.test("errors: 'nothing was changed' only when that's certain", () => {
  for (const error of ["unsure", "unsure_stale", "saved_not_read"]) {
    const text = errorText({ error }, "OpenAI");
    assertEquals(/nothing was changed|wasn't saved/i.test(text), false, text);
  }
});

Deno.test("errors: no answer also points at ADMIN_ORIGIN, which looks the same from here", () => {
  assert(errorText({ error: "offline" }, "OpenAI").includes("ADMIN_ORIGIN"));
});

// --- Calls to admin-ai ---

/** Answers each call to admin-ai with the next reply; an Error means no connection. */
function api(...replies: (Response | Error)[]) {
  const actions: string[] = [];
  const call = createApi(
    { adminAiUrl: "https://ref.supabase.co/x", publishableKey: "p" },
    { token: () => Promise.resolve("t") },
    (_url: string, init: { body: string }) => {
      actions.push(JSON.parse(init.body).action);
      const reply = replies.shift();
      if (!reply) throw new Error("unexpected call");
      return reply instanceof Error
        ? Promise.reject(reply)
        : Promise.resolve(reply);
    },
  );
  return { call, actions };
}
const settings = (n: number) => Response.json({ state: { n } });
const failed = (status: number, error?: string) =>
  error
    ? Response.json({ error }, { status })
    : new Response("<html>", { status });
const CHANGE = { action: "save_key" };

Deno.test("api: a refused change says so, with the settings as they are now", async () => {
  const { call, actions } = api(failed(409, "conflict"), settings(2));
  assertEquals(await call(CHANGE), { error: "conflict", state: { n: 2 } });
  assertEquals(actions, ["save_key", "state"]);
});

Deno.test("api: saved but not read back counts as saved", async () => {
  const saved = () => failed(502, "saved_not_read");
  assertEquals(await api(saved(), settings(2)).call(CHANGE), {
    state: { n: 2 },
  });
  assertEquals(
    (await api(saved(), new Error("offline")).call(CHANGE)).error,
    "saved_not_read",
  );
});

Deno.test("api: a lost or unclear answer to a change is never reported as 'not saved'", async () => {
  const unclear = [
    new Error("offline"),
    failed(500, "internal"),
    failed(504),
    new Response("cut off"),
  ];
  for (const reply of unclear) {
    assertEquals(await api(reply, settings(2)).call(CHANGE), {
      error: "unsure",
      state: { n: 2 },
    });
  }
  assertEquals(
    await api(new Error("offline"), new Error("offline")).call(CHANGE),
    { error: "unsure_stale" },
  );
});

Deno.test("api: loading the settings isn't a change, and a refused session ends it", async () => {
  const load = { action: "state" };
  assertEquals(await api(settings(1)).call(load), { state: { n: 1 } });
  assertEquals(await api(new Error("offline")).call(load), {
    error: "offline",
  });
  assertEquals(await api(failed(500, "internal")).call(load), {
    error: "internal",
  });
  for (
    const reply of [
      failed(401, "unauthorized"),
      failed(403, "second_step_needed"),
    ]
  ) assertEquals(await api(reply).call(CHANGE), { error: "unauthorized" });
});

// --- Session ---

const CONFIG = {
  supabaseUrl: "https://ref.supabase.co",
  publishableKey: "sb_publishable_x",
};
const TOKENS = { access_token: "a2", refresh_token: "r2", expires_in: 3600 };

function setup(answers: Record<string, unknown>) {
  const items = new Map<string, string>();
  const calls: string[] = [];
  const clock = { ms: 1_000_000 };
  const session = createSession(CONFIG, {
    now: () => clock.ms,
    storage: {
      getItem: (name: string) => items.get(name) ?? null,
      setItem: (name: string, value: string) => items.set(name, value),
      removeItem: (name: string) => items.delete(name),
    },
    fetch: (url: string, init: RequestInit) => {
      const call = `${init.method} ${url.split("/auth/v1")[1]}`;
      calls.push(call);
      const answer = answers[call];
      return Promise.resolve(
        answer instanceof Response
          ? answer.clone()
          : Response.json(answer ?? {}),
      );
    },
  });
  return { session, items, calls, clock };
}

const totp = { id: "f1", factor_type: "totp", status: "verified" };
const signInAnswers = (factors: unknown[]) => ({
  "POST /token?grant_type=password": {
    ...TOKENS,
    access_token: "a1",
    user: { factors },
  },
  "POST /factors/f1/challenge": { id: "c1" },
  "POST /factors/f1/verify": TOKENS,
});

Deno.test("session: signed in only after the code", async () => {
  const { session, items } = setup(signInAnswers([totp]));
  assertEquals(await session.signIn("a@example.test", "pw", "123 456"), null);
  assertEquals(await session.token(), "a2");
  assertEquals(items.size, 1);
});

Deno.test("session: a missing or wrong code ends the half-made session", async () => {
  const missing = setup(signInAnswers([totp]));
  await assertRejects(
    () => missing.session.signIn("a@example.test", "pw", ""),
    AuthError,
    "code_missing",
  );
  const wrong = setup({
    ...signInAnswers([totp]),
    "POST /factors/f1/verify": Response.json({
      error_code: "mfa_verification_failed",
    }, { status: 422 }),
  });
  await assertRejects(
    () => wrong.session.signIn("a@example.test", "pw", "000000"),
    AuthError,
    "mfa_verification_failed",
  );
  for (const { session, items, calls } of [missing, wrong]) {
    assertEquals(calls.at(-1), "POST /logout?scope=local");
    assertEquals([items.size, session.active()], [0, false]);
  }
});

Deno.test("session: the first sign-in sets up the authenticator, clearing a half-done one", async () => {
  const { session, calls } = setup({
    ...signInAnswers([{
      id: "old",
      factor_type: "totp",
      status: "unverified",
    }]),
    "POST /factors": { id: "f1", totp: { qr_code: "<svg/>", secret: "ABC" } },
  });
  const setUp = await session.signIn("a@example.test", "pw", "");
  assertEquals([setUp?.qrCode, setUp?.secret], ["<svg/>", "ABC"]);
  assert(calls.includes("DELETE /factors/old"));
  assertEquals(session.active(), false);
  await setUp?.finish("123456");
  assertEquals(session.active(), true);
});

Deno.test("session: over after 30 minutes without activity, however fresh the token", async () => {
  const { session, clock } = setup(signInAnswers([totp]));
  await session.signIn("a@example.test", "pw", "123456");
  clock.ms += IDLE_LIMIT_MS - 1;
  session.touch();
  clock.ms += IDLE_LIMIT_MS - 1;
  assertEquals(session.active(), true);
  clock.ms += 1;
  assertEquals([session.active(), await session.token()], [false, null]);
  session.touch();
  assertEquals(session.active(), false);
  assertEquals(IDLE_LIMIT_MS, 1_800_000);
});

Deno.test("session: the token is refreshed once, and refreshing isn't activity", async () => {
  const { session, calls, clock } = setup({
    ...signInAnswers([totp]),
    "POST /factors/f1/verify": { ...TOKENS, expires_in: 600 },
    "POST /token?grant_type=refresh_token": { ...TOKENS, access_token: "a3" },
  });
  await session.signIn("a@example.test", "pw", "123456");
  clock.ms += 590_000;
  const tokens = await Promise.all([session.token(), session.token()]);
  assertEquals(tokens, ["a3", "a3"]);
  assertEquals(calls.filter((c) => c.includes("refresh_token")).length, 1);
  clock.ms += IDLE_LIMIT_MS - 590_000;
  assertEquals(session.active(), false);
});
