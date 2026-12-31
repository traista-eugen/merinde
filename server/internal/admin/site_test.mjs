// The page's own tests: node --test internal/admin/site_test.mjs. Go's tests check the files, the headers and the API.
import assert from "node:assert/strict";
import { test } from "node:test";
import {
  change,
  errorText,
  noneUsable,
  price,
  seconds,
  serverLines,
  usageRows,
  when,
} from "./site/format.js";
import { createApi } from "./site/api.js";
import {
  createSession,
  IDLE_LIMIT_MS,
  SignInError,
} from "./site/session.js";

const assertEquals = assert.deepEqual;
const PROVIDERS = [
  { id: "anthropic", label: "Anthropic", models: [] },
  {
    id: "openai",
    label: "OpenAI",
    models: [
      { id: "gpt-6-luna", label: "GPT-6 Luna" },
      { id: "gpt-6.1-terra", label: "GPT-6.1 Terra" },
    ],
  },
  { id: "meta", label: "Meta", models: [] },
];

test("in use: says when no chosen provider has a key the server can use", () => {
  const state = (...keys) => ({ order: keys.map((_, i) => `p${i}`), providers: keys.map((key, i) => ({ id: `p${i}`, key })) });
  const unreadable = { source: "saved", unreadable: true };
  assertEquals([
    noneUsable(state()),
    noneUsable(state(unreadable)),
    noneUsable(state(unreadable, null)),
    noneUsable(state(unreadable, { source: "saved" })),
    noneUsable(state({ source: "secret" })),
  ], [false, true, true, false, false]);
});

test("server: says when a backup is missing or a certificate has a problem", () => {
  const now = new Date("2026-12-27T18:00:00Z");
  const lines = (server) => serverLines(server, now, "Europe/Bucharest");
  const bad = (at) => lines({ backup: { at } })[0].bad;
  assertEquals([bad(null), bad("2026-12-26T01:15:00Z"), bad("2026-12-27T01:15:00Z")], [true, true, false]);
  assertEquals(lines({
    certificates: [
      { name: "api.example.test", until: "2027-03-01T10:00:00Z", problem: "" },
      { name: "admin.example.test", until: null, problem: "leads nowhere yet" },
    ],
    backup: null,
  }), [
    { name: "api.example.test", text: "HTTPS certificate until 1 Mar 2027, 12:00", bad: false },
    { name: "admin.example.test", text: "leads nowhere yet", bad: true },
  ]);
  assertEquals(lines({ certificates: null, backup: null }), []);
  const aside = lines({ backup: { at: "2026-12-27T01:15:00Z", aside: ["aside-1.tar.age"] } })[1];
  assertEquals([aside.name, aside.bad, aside.text.includes("aside-1.tar.age")], ["Missing data", true, true]);
  assertEquals(lines({ disk: { free: 9.5 * 2 ** 30, no_photos: false } }), [{ name: "Disk", text: "9.5 GB free", bad: false }]);
  const [disk] = lines({ disk: { free: 2 ** 31, no_photos: true } });
  assertEquals([disk.bad, disk.text.startsWith("2.0 GB free. New photos are refused")], [true, true]);
});

// --- Words ---

test("format: prices, durations and dates", () => {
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
  const at = (iso) => when(iso, now, "Europe/Bucharest");
  assertEquals(at("2026-12-27T17:59:30Z"), "just now");
  assertEquals(at("2026-12-27T07:05:00Z"), "today, 09:05");
  assertEquals(at("2026-10-30T16:40:00Z"), "30 Oct, 18:40");
  assertEquals(at("2025-10-30T16:40:00Z"), "30 Oct 2025, 18:40");
});

test("history: one clear line per kind of change", () => {
  const line = (action, subject, from_value, to_value) => change({ action, subject, from_value, to_value }, PROVIDERS);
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

test("usage: a row per provider and a total", () => {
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

test("errors: a sentence with the provider's name, and one for anything unknown", () => {
  const refused = { error: "key_test_failed", reason: "key_refused" };
  assert(errorText(refused, "OpenAI").startsWith("OpenAI refused this key."));
  assertEquals(
    errorText({ error: "???" }, "OpenAI"),
    "That didn't work. Nothing was changed.",
  );
});

test("errors: 'nothing was changed' only when that's certain", () => {
  for (const error of ["unsure", "unsure_stale", "saved_not_read"]) {
    const text = errorText({ error }, "OpenAI");
    assertEquals(/nothing was changed|wasn't saved/i.test(text), false, text);
  }
});

// --- Reading and changing the settings ---

/** Answers each call to the backend with the next reply; an Error means no connection. */
function api(...replies) {
  const actions = [];
  const call = createApi((url, init) => {
    assertEquals(url, "/api/settings");
    actions.push(JSON.parse(init.body).action);
    const reply = replies.shift();
    if (!reply) throw new Error("unexpected call");
    return reply instanceof Error
      ? Promise.reject(reply)
      : Promise.resolve(reply);
  });
  return { call, actions };
}
const settings = (n) => Response.json({ state: { n } });
const failed = (status, error) =>
  error
    ? Response.json({ error }, { status })
    : new Response("<html>", { status });
const CHANGE = { action: "save_key" };

test("api: a refused change says so, with the settings as they are now", async () => {
  const { call, actions } = api(failed(409, "conflict"), settings(2));
  assertEquals(await call(CHANGE), { error: "conflict", state: { n: 2 } });
  assertEquals(actions, ["save_key", "state"]);
});

test("api: saved but not read back counts as saved", async () => {
  const saved = () => failed(502, "saved_not_read");
  assertEquals(await api(saved(), settings(2)).call(CHANGE), {
    state: { n: 2 },
  });
  assertEquals(
    (await api(saved(), new Error("offline")).call(CHANGE)).error,
    "saved_not_read",
  );
});

test("api: a lost or unclear answer to a change is never reported as 'not saved'", async () => {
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

test("api: loading the settings isn't a change, and a refused session ends it", async () => {
  const load = { action: "state" };
  assertEquals(await api(settings(1)).call(load), { state: { n: 1 } });
  assertEquals(await api(new Error("offline")).call(load), {
    error: "offline",
  });
  assertEquals(await api(failed(500, "internal")).call(load), {
    error: "internal",
  });
  assertEquals(await api(failed(401, "unauthorized")).call(CHANGE), {
    error: "unauthorized",
  });
});

// --- Session ---

/** Answers each request to `path` with `answers[path]`. */
function setup(answers = {}) {
  const calls = [];
  const clock = { ms: 1_000_000 };
  const session = createSession({
    now: () => clock.ms,
    fetch: (path, init) => {
      calls.push([path, JSON.parse(init.body)]);
      const answer = answers[path];
      if (answer instanceof Error) return Promise.reject(answer);
      return Promise.resolve(
        answer instanceof Response
          ? answer.clone()
          : Response.json(answer ?? {}),
      );
    },
  });
  return { session, calls, clock };
}
const signIn = { "/api/sign-in": { setup: null } };

test("session: signed in only after the code", async () => {
  const { session, calls } = setup(signIn);
  assertEquals(session.active(), false);
  assertEquals(await session.signIn("a@example.test", "pw", "123 456"), null);
  assertEquals(session.active(), true);
  assertEquals(calls, [["/api/sign-in", {
    email: "a@example.test",
    password: "pw",
    code: "123 456",
  }]]);
});

test("session: refused, or no answer: the reason, and not signed in", async () => {
  for (
    const [answer, code] of [
      [failed(403, "code_missing"), "code_missing"],
      [failed(403, "wrong_code"), "wrong_code"],
      [failed(500), "internal"],
      [new Error("offline"), "offline"],
    ]
  ) {
    const { session } = setup({ "/api/sign-in": answer });
    await assert.rejects(
      () => session.signIn("a@example.test", "pw", ""),
      (error) => error instanceof SignInError && error.code === code,
    );
    assertEquals(session.active(), false);
  }
});

test("session: the first sign-in sets up the authenticator", async () => {
  const answers = {
    "/api/sign-in": { setup: { qr: "data:image/png;base64,AA", secret: "ABC" } },
    "/api/code": failed(403, "wrong_code"),
  };
  const { session, calls } = setup(answers);
  const setUp = await session.signIn("a@example.test", "pw", "");
  assertEquals([setUp.qr, setUp.secret], ["data:image/png;base64,AA", "ABC"]);
  await assert.rejects(() => setUp.finish("000000"), SignInError);
  assertEquals(session.active(), false);
  answers["/api/code"] = {};
  await setUp.finish("123456");
  assertEquals(calls.at(-1), ["/api/code", { code: "123456" }]);
  assertEquals(session.active(), true);
});

test("session: over after 30 minutes without activity", async () => {
  const { session, clock } = setup(signIn);
  await session.signIn("a@example.test", "pw", "123456");
  clock.ms += IDLE_LIMIT_MS - 1;
  session.touch();
  clock.ms += IDLE_LIMIT_MS - 1;
  assertEquals(session.active(), true);
  clock.ms += 1;
  assertEquals(session.active(), false);
  session.touch();
  assertEquals(session.active(), false);
  assertEquals(IDLE_LIMIT_MS, 1_800_000);
});

test("session: the backend hears of activity, at most once a minute", async () => {
  const { session, calls, clock } = setup({
    ...signIn,
    "/api/touch": new Error("offline"),
  });
  await session.signIn("a@example.test", "pw", "123456");
  for (let second = 0; second < 150; second++) {
    clock.ms += 1_000;
    session.touch();
  }
  assertEquals(calls.filter(([path]) => path === "/api/touch").length, 2);
});

test("session: signing out tells the backend, and works without it", async () => {
  const { session, calls } = setup({
    ...signIn,
    "/api/sign-out": new Error("offline"),
  });
  await session.signIn("a@example.test", "pw", "123456");
  await session.signOut();
  assertEquals(calls.at(-1), ["/api/sign-out", {}]);
  assertEquals(session.active(), false);
});
