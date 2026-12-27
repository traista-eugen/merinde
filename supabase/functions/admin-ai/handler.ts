import {
  type AiDeps,
  CATALOGUE,
  defaultModel,
  isListedModel,
  isProvider,
  type Provider,
  PROVIDERS,
  TASK_GROUPS,
  type TaskGroup,
} from "../_shared/ai/mod.ts";
import type { Env } from "../_shared/supabase-keys.ts";
import {
  authenticateUser,
  passedSecondStep,
  type UserDeps,
} from "../_shared/user.ts";
import { testKey, testOnSamples } from "./checks.ts";
import {
  adminStore,
  type KeyTest,
  type Store,
  type StoredState,
  StoreError,
} from "./store.ts";

/** A passed key test this fresh isn't repeated, so Undo is immediate. */
const TEST_FRESH_MS = 10 * 60_000;
const MAX_BODY_CHARS = 10_000;
/** No spaces or line breaks, and long enough that 4 shown characters give nothing away. */
const KEY_FORMAT = /^[\x21-\x7e]{16,400}$/;

export interface AdminAiDeps extends UserDeps {
  /** The admin website's address; browsers on any other one are refused. */
  adminOrigin?: string;
  env?: Env;
  ai?: AiDeps;
}

/** An answer other than 200. `error` is a code; the page has the words. */
class Refusal extends Error {
  constructor(
    readonly status: number,
    readonly error: string,
    readonly extra: Record<string, unknown> = {},
  ) {
    super(error);
  }
}

/**
 * POST `{ action, … }` from a signed-in admin who passed the second step.
 * Every action answers `{ state }`: the settings after it. `saved_not_read`
 * means the change was saved but the settings after it couldn't be read; any
 * other 5xx says nothing about whether it was saved.
 *
 * | action | also needs |
 * |---|---|
 * | `state` | |
 * | `save_key` | `provider`, `key` |
 * | `remove_key` | `provider` |
 * | `set_order` | `expected`, `order`; `age_rule_settled: true` to turn on Gemini |
 * | `set_model` | `provider`, `model` |
 * | `set_task` | `task`, `provider` or null |
 * | `test_samples` | `provider` |
 */
export async function handleAdminAi(
  req: Request,
  deps: AdminAiDeps,
): Promise<Response> {
  const origin = req.headers.get("origin");
  const allowed = origin !== null && origin === deps.adminOrigin;
  const headers: Record<string, string> = {
    "Cache-Control": "no-store",
    Vary: "Origin",
    ...(allowed ? { "Access-Control-Allow-Origin": origin } : {}),
  };
  const answer = (status: number, body: unknown) =>
    Response.json(body, { status, headers });

  if (origin !== null && !allowed) {
    return answer(403, { error: "wrong_origin" });
  }
  if (req.method === "OPTIONS") {
    return new Response(null, {
      status: 204,
      headers: {
        ...headers,
        "Access-Control-Allow-Methods": "POST",
        "Access-Control-Allow-Headers": "authorization, apikey, content-type",
        "Access-Control-Max-Age": "600",
      },
    });
  }
  if (req.method !== "POST") {
    return answer(405, { error: "method_not_allowed" });
  }

  try {
    const caller = await authenticateUser(req, deps);
    if (!caller) throw new Refusal(401, "unauthorized");
    if (!passedSecondStep(caller)) {
      throw new Refusal(403, "second_step_needed");
    }
    const store = adminStore(caller.userId, deps);
    if (!await store.isAdmin()) throw new Refusal(403, "not_admin");

    const body = await readBody(req);
    await act(body, store, deps);
    let state: StoredState;
    try {
      state = await store.state();
    } catch (err) {
      if (body.action === "state") throw err;
      console.error("[admin-ai] saved, but couldn't read the settings", err);
      return answer(502, { error: "saved_not_read" });
    }
    return answer(200, { state: describe(state, deps) });
  } catch (err) {
    if (err instanceof Refusal) {
      return answer(err.status, { error: err.error, ...err.extra });
    }
    if (err instanceof StoreError) {
      return err.kind === "conflict"
        ? answer(409, { error: "conflict" })
        : err.kind === "not_admin"
        ? answer(403, { error: "not_admin" })
        : answer(400, { error: "not_possible", message: err.message });
    }
    console.error("[admin-ai] unexpected error", err);
    return answer(500, { error: "internal" });
  }
}

async function readBody(req: Request): Promise<Record<string, unknown>> {
  const text = await req.text();
  if (text.length > MAX_BODY_CHARS) throw new Refusal(413, "too_large");
  let body: unknown;
  try {
    body = JSON.parse(text);
  } catch {
    // Never echo the text: it can hold a key.
    throw new Refusal(400, "bad_request");
  }
  if (typeof body !== "object" || body === null || Array.isArray(body)) {
    throw new Refusal(400, "bad_request");
  }
  return body as Record<string, unknown>;
}

async function act(
  body: Record<string, unknown>,
  store: Store,
  deps: AdminAiDeps,
): Promise<void> {
  switch (body.action) {
    case "state":
      return;

    case "save_key": {
      const provider = requireProvider(body.provider);
      const key = typeof body.key === "string" ? body.key.trim() : "";
      if (!KEY_FORMAT.test(key)) throw new Refusal(400, "bad_key_format");
      const state = await store.state();
      const model = modelOf(state, provider);
      const test = await testKey({ provider, model, apiKey: key }, deps.ai);
      if (!test.ok) {
        throw new Refusal(422, "key_test_failed", { reason: test.error });
      }
      // Gemini waits for its age rule, so a key alone doesn't turn it on.
      return await store.saveKey(provider, key, test, provider !== "gemini");
    }

    case "remove_key":
      return await store.removeKey(requireProvider(body.provider));

    case "set_order": {
      const expected = requireProviders(body.expected);
      const order = requireProviders(body.order);
      const turnedOn = order.filter((p) => !expected.includes(p));
      if (turnedOn.includes("gemini") && body.age_rule_settled !== true) {
        throw new Refusal(400, "age_rule");
      }
      const state = await store.state();
      const toTest = order.filter((provider, index) =>
        turnedOn.includes(provider) ||
        (index === 0 && provider !== expected[0])
      );
      for (const provider of toTest) {
        await requireWorkingKey(state, provider, store, deps);
      }
      return await store.setOrder(expected, order);
    }

    case "set_model": {
      const provider = requireProvider(body.provider);
      if (!isListedModel(provider, body.model)) {
        throw new Refusal(400, "unknown_model");
      }
      const model = body.model as string;
      const state = await store.state();
      // An account can have a working key and no access to this model.
      if (state.order.includes(provider)) {
        await requireWorkingKey(state, provider, store, deps, model);
      }
      return await store.setModel(provider, model);
    }

    case "set_task": {
      if (!Object.hasOwn(TASK_GROUPS, String(body.task))) {
        throw new Refusal(400, "unknown_task");
      }
      return await store.setTaskProvider(
        body.task as TaskGroup,
        body.provider === null ? null : requireProvider(body.provider),
      );
    }

    case "test_samples": {
      const provider = requireProvider(body.provider);
      const state = await store.state();
      const apiKey = await keyOf(provider, store, deps);
      if (!apiKey) throw new Refusal(400, "no_key");
      const model = modelOf(state, provider);
      const samples = await testOnSamples(
        { provider, model, apiKey },
        deps.ai,
      );
      return await store.saveTest(provider, null, samples);
    }

    default:
      throw new Refusal(400, "unknown_action");
  }
}

/** Tests the key a provider would run on, unless it just passed. */
async function requireWorkingKey(
  state: StoredState,
  provider: Provider,
  store: Store,
  deps: AdminAiDeps,
  model = modelOf(state, provider),
): Promise<void> {
  const last = state.providers[provider].key_test;
  if (
    last?.ok && last.model === model &&
    Date.now() - Date.parse(last.at) < TEST_FRESH_MS
  ) return;
  const apiKey = await keyOf(provider, store, deps);
  if (!apiKey) throw new Refusal(400, "no_key");
  const test: KeyTest = await testKey({ provider, model, apiKey }, deps.ai);
  // A failed try of another model says nothing about the model in use.
  if (test.ok || model === modelOf(state, provider)) {
    await store.saveTest(provider, test, null);
  }
  if (!test.ok) {
    throw new Refusal(422, "key_test_failed", { reason: test.error });
  }
}

async function keyOf(
  provider: Provider,
  store: Store,
  deps: AdminAiDeps,
): Promise<string | null> {
  return await store.key(provider) ?? secretKey(provider, deps);
}

/** The key set as a backend secret, used while none is saved on the website. */
function secretKey(provider: Provider, deps: AdminAiDeps): string | null {
  const env = deps.env ?? ((name: string) => Deno.env.get(name));
  return env(CATALOGUE[provider].envKey) || null;
}

function modelOf(state: StoredState, provider: Provider): string {
  const { model } = state.providers[provider];
  return model && isListedModel(provider, model)
    ? model
    : defaultModel(provider);
}

function requireProvider(value: unknown): Provider {
  if (!isProvider(value)) throw new Refusal(400, "unknown_provider");
  return value;
}

function requireProviders(value: unknown): Provider[] {
  if (!Array.isArray(value)) throw new Refusal(400, "bad_request");
  return value.map(requireProvider);
}

/** The stored state with names, models and prices, and never a key. */
function describe(state: StoredState, deps: AdminAiDeps) {
  return {
    order: state.order,
    providers: PROVIDERS.map((id) => {
      const row = state.providers[id];
      return {
        id,
        label: CATALOGUE[id].label,
        model: modelOf(state, id),
        models: CATALOGUE[id].models,
        key: row.key_last4
          ? {
            source: "saved",
            last4: row.key_last4,
            saved_at: row.key_saved_at,
            saved_by: row.key_saved_by,
          }
          : secretKey(id, deps)
          ? { source: "secret" }
          : null,
        key_test: row.key_test,
        sample_test: row.sample_test,
      };
    }),
    tasks: state.tasks,
    month_start: state.month_start,
    usage: usageByProvider(state.usage),
    history: state.history,
  };
}

function usageByProvider(rows: StoredState["usage"]) {
  return PROVIDERS.flatMap((provider) => {
    const own = rows.filter((row) => row.provider === provider);
    if (own.length === 0) return [];
    const total = (pick: (row: typeof own[number]) => number) =>
      own.reduce((sum, row) => sum + pick(row), 0);
    return [{
      provider,
      calls: total((row) => row.calls),
      failed: total((row) => row.failed),
      total_ms: total((row) => row.total_ms),
      timed_calls: total((row) => row.timed_calls),
      cost_usd: total((row) => {
        // Models outside the list (Spark 1.2, for audio) cost the same as the first one.
        const { price } = CATALOGUE[provider].models.find((m) =>
          m.id === row.model
        ) ?? CATALOGUE[provider].models[0];
        return (row.prompt_tokens * price.input +
          row.completion_tokens * price.output) / 1_000_000;
      }),
    }];
  });
}
