import { assert, assertEquals, assertStringIncludes } from "jsr:@std/assert@^1";
import { type AiTask, callAi } from "./client.ts";
import { AiError } from "./errors.ts";
import type { Provider } from "./models.ts";
import {
  ANTHROPIC_API_URL,
  anthropicSchema,
  GEMINI_API_URL,
  META_API_URL,
  OPENAI_API_URL,
} from "./providers.ts";
import type { JsonSchema } from "./schema.ts";
import type { Target } from "./targets.ts";
import { completion, memorySink, message, mockFetch } from "./testing.ts";
import { LABEL_READ_TASK } from "./tasks/label-read.ts";
import { MEAL_PLAN_TASK } from "./tasks/meal-plan.ts";
import { PANTRY_PARSE_TASK } from "./tasks/pantry-parse.ts";
import { RECEIPT_PARSE_TASK } from "./tasks/receipt-parse.ts";
import { RECIPE_EDIT_TASK } from "./tasks/recipe-edit.ts";
import { RECIPE_GENERATE_TASK } from "./tasks/recipe-generate.ts";
import { RECIPE_VARIANT_TASK } from "./tasks/recipe-variant.ts";

const TASK: AiTask = {
  name: "test-dish",
  system: "Name a dish.",
  schema: {
    type: "object",
    properties: {
      dish: { type: "string" },
      portions: { type: "integer", minimum: 1, maximum: 12 },
      course: { type: ["string", "null"], enum: ["soup", "main", null] },
    },
    required: ["dish", "portions", "course"],
    additionalProperties: false,
  },
  reasoningEffort: "minimal",
  maxTokens: 900,
};
const DISH = { dish: "Ciorbă de legume", portions: 4, course: "soup" };
const VALID = JSON.stringify(DISH);
const CALL = { locale: "ro", input: "Ceva cald", householdId: "hh-1" };

const TARGETS: Record<Provider, Target> = {
  meta: { provider: "meta", model: "muse-spark-1.3", apiKey: "key-meta" },
  openai: { provider: "openai", model: "gpt-6-luna", apiKey: "key-openai" },
  anthropic: {
    provider: "anthropic",
    model: "claude-haiku-5-5",
    apiKey: "key-anthropic",
  },
  gemini: {
    provider: "gemini",
    model: "gemini-3.5-flash-lite",
    apiKey: "key-gemini",
  },
};

function setup(order: Provider[], ...replies: Parameters<typeof mockFetch>[0]) {
  const mock = mockFetch(replies);
  const usage = memorySink();
  return {
    deps: {
      fetch: mock.fetch,
      targets: order.map((provider) => TARGETS[provider]),
      usageSink: usage.sink,
    },
    requests: mock.requests,
    rows: usage.rows,
  };
}

async function failure(run: () => Promise<unknown>): Promise<AiError> {
  try {
    await run();
  } catch (err) {
    assert(err instanceof AiError, `not an AiError: ${err}`);
    return err;
  }
  throw new Error("expected an AiError");
}

// --- What each provider gets ---

Deno.test("openai: strict schema, its own token field, no stored conversation", async () => {
  const { deps, requests } = setup(["openai"], completion(VALID));
  const result = await callAi(TASK, CALL, deps);

  assertEquals([result.data, result.provider, result.model], [
    DISH,
    "openai",
    "gpt-6-luna",
  ]);
  const [{ url, headers, body }] = requests;
  const sent = body as Record<string, unknown>;
  assertEquals(url, OPENAI_API_URL);
  assertEquals(headers.get("authorization"), "Bearer key-openai");
  assertEquals(sent.store, false);
  assertEquals(sent.max_completion_tokens, 900);
  assertEquals("max_tokens" in sent, false);
  assertEquals(sent.reasoning_effort, "low");
  assertEquals(sent.response_format, {
    type: "json_schema",
    json_schema: { name: "test-dish", schema: TASK.schema, strict: true },
  });
});

Deno.test("anthropic: Messages request, and the text is read past thinking blocks", async () => {
  const { deps, requests } = setup(["anthropic"], message(VALID));
  const result = await callAi(TASK, CALL, deps);

  assertEquals(result.data, DISH);
  assertEquals(result.usage, { prompt_tokens: 100, completion_tokens: 20 });
  const [{ url, headers, body }] = requests;
  const sent = body as {
    max_tokens: number;
    system: string;
    messages: unknown;
    output_config: { effort: string; format: { type: string } };
  };
  assertEquals(url, ANTHROPIC_API_URL);
  assertEquals(headers.get("x-api-key"), "key-anthropic");
  assertEquals(headers.get("authorization"), null);
  assertEquals(headers.get("anthropic-version"), "2026-10-21");
  assertEquals(sent.max_tokens, 900);
  assertStringIncludes(sent.system, "Name a dish.");
  assertEquals(sent.messages, [{ role: "user", content: "Ceva cald" }]);
  assertEquals(sent.output_config.effort, "low");
  assertEquals(sent.output_config.format.type, "json_schema");
});

Deno.test("anthropic: max_tokens is always sent, and images use source blocks", async () => {
  const { deps, requests } = setup(["anthropic"], message(VALID));
  await callAi({ ...TASK, maxTokens: undefined }, {
    ...CALL,
    input: [
      { type: "text", text: "Read this" },
      { type: "image", url: "https://example.supabase.co/r.jpg" },
      { type: "image", base64: "/9j/4AAQ", mimeType: "image/jpeg" },
    ],
  }, deps);

  const sent = requests[0].body as {
    max_tokens: number;
    messages: { content: unknown }[];
  };
  assert(sent.max_tokens > 0);
  assertEquals(sent.messages[0].content, [
    { type: "text", text: "Read this" },
    {
      type: "image",
      source: { type: "url", url: "https://example.supabase.co/r.jpg" },
    },
    {
      type: "image",
      source: { type: "base64", media_type: "image/jpeg", data: "/9j/4AAQ" },
    },
  ]);
});

Deno.test("gemini: photos by URL are sent as bytes, and the effort is capped at high", async () => {
  const { deps, requests } = setup(
    ["gemini"],
    new Response(new Uint8Array([255, 216, 255]), {
      headers: { "content-type": "image/jpeg" },
    }),
    completion(VALID),
  );
  await callAi({ ...TASK, reasoningEffort: "max" }, {
    ...CALL,
    input: [{
      type: "image",
      url: "https://example.supabase.co/r.jpg?token=t",
    }],
  }, deps);

  assertEquals(requests[0].url, "https://example.supabase.co/r.jpg?token=t");
  assertEquals(requests[0].headers.get("authorization"), null);
  assertEquals(requests[1].url, GEMINI_API_URL);
  const sent = requests[1].body as {
    reasoning_effort: string;
    messages: { content: unknown }[];
  };
  assertEquals(sent.reasoning_effort, "high");
  assertEquals(sent.messages[1].content, [
    { type: "image_url", image_url: { url: "data:image/jpeg;base64,/9j/" } },
  ]);
});

Deno.test("gemini: a photo that can't be read is an error without its signed URL", async () => {
  const { deps } = setup(["gemini"], new Response("no", { status: 403 }));
  const err = await failure(() =>
    callAi(TASK, {
      ...CALL,
      input: [{ type: "image", url: "https://example.com/r.jpg?token=secret" }],
    }, deps)
  );
  assertEquals(err.code, "upstream");
  assertEquals(
    JSON.stringify([err.message, err.details]).includes("secret"),
    false,
  );
});

// --- Schemas ---

Deno.test("anthropic schema: limits move to the description, null enums become anyOf", () => {
  assertEquals(anthropicSchema(TASK.schema), {
    type: "object",
    properties: {
      dish: { type: "string" },
      portions: {
        type: "integer",
        description: "Must be at least 1 and at most 12.",
      },
      course: {
        anyOf: [{ type: "string", enum: ["soup", "main"] }, { type: "null" }],
      },
    },
    required: ["dish", "portions", "course"],
    additionalProperties: false,
  });
});

Deno.test("anthropic schema: every task's schema has only what the API takes, with at most 16 unions", () => {
  for (
    const task of [
      LABEL_READ_TASK,
      MEAL_PLAN_TASK,
      PANTRY_PARSE_TASK,
      RECEIPT_PARSE_TASK,
      RECIPE_EDIT_TASK,
      RECIPE_GENERATE_TASK,
      RECIPE_VARIANT_TASK,
    ]
  ) {
    let unions = 0;
    const walk = (schema: JsonSchema) => {
      for (const word of ["minimum", "maximum", "maxItems"] as const) {
        assertEquals(schema[word], undefined, `${task.name}: ${word}`);
      }
      assert((schema.minItems ?? 0) <= 1, `${task.name}: minItems`);
      if (schema.anyOf) {
        assertEquals(
          Object.keys(schema).filter((k) =>
            !["anyOf", "title", "description"].includes(k)
          ),
          [],
          `${task.name}: keywords next to anyOf`,
        );
      }
      if (schema.anyOf || Array.isArray(schema.type)) unions++;
      Object.values(schema.properties ?? {}).forEach(walk);
      if (schema.items) walk(schema.items);
      schema.anyOf?.forEach(walk);
    };
    walk(anthropicSchema(task.schema));
    assert(unions <= 16, `${task.name}: ${unions} unions`);
  }
});

Deno.test("anthropic: the reply is still checked against the full schema", async () => {
  const { deps, requests } = setup(
    ["anthropic"],
    message(JSON.stringify({ ...DISH, portions: 40 })),
    message(VALID),
  );
  const result = await callAi(TASK, CALL, deps);
  assertEquals(result.attempts, 2);
  assertEquals(requests.length, 2);
});

Deno.test("anthropic: an enum in another case is put right, not retried", async () => {
  const { deps } = setup(
    ["anthropic"],
    message(JSON.stringify({ ...DISH, course: "Soup" })),
  );
  assertEquals((await callAi(TASK, CALL, deps)).data, DISH);
});

// --- Backups ---

Deno.test("backup: one try on the next provider after two invalid replies", async () => {
  const { deps, requests, rows } = setup(
    ["meta", "anthropic", "openai"],
    completion("nope"),
    completion("nope"),
    message("nope"),
    completion(VALID),
  );
  const result = await callAi(TASK, CALL, deps);

  assertEquals(requests.map((r) => r.url), [
    META_API_URL,
    META_API_URL,
    ANTHROPIC_API_URL,
    OPENAI_API_URL,
  ]);
  assertEquals([result.provider, result.model, result.attempts], [
    "openai",
    "gpt-6-luna",
    4,
  ]);
  assertEquals(rows.map((row) => [row.provider, row.ok]), [
    ["meta", false],
    ["meta", false],
    ["anthropic", false],
    ["openai", true],
  ]);
});

Deno.test("backup: used at once when the primary is down, unreachable or refuses the key", async () => {
  const down = [
    () => new Response("overloaded", { status: 529 }),
    () => new Response("bad key", { status: 401 }),
    () => {
      throw new TypeError("connection reset");
    },
  ];
  for (const reply of down) {
    const { deps, requests, rows } = setup(
      ["anthropic", "openai"],
      reply,
      completion(VALID),
    );
    const result = await callAi(TASK, CALL, deps);
    assertEquals(result.provider, "openai");
    assertEquals(requests.length, 2);
    assertEquals(rows.map((row) => row.ok), [false, true]);
    // The failed call has no counts, and doesn't hide the good one's.
    assertEquals(result.usage, { prompt_tokens: 100, completion_tokens: 20 });
  }
});

Deno.test("backup: a hanging primary leaves time for the next, inside one limit", async () => {
  const { deps, requests } = setup(
    ["anthropic", "openai"],
    ({ signal }) =>
      new Promise<Response>((_, reject) =>
        signal?.addEventListener(
          "abort",
          () => reject(new DOMException("aborted", "AbortError")),
        )
      ),
    completion(VALID),
  );
  const started = Date.now();
  const result = await callAi(TASK, CALL, { ...deps, timeoutMs: 200 });
  assertEquals(result.provider, "openai");
  assertEquals(requests.length, 2);
  assert(Date.now() - started < 1_000);
});

Deno.test("backup: when all fail, the primary's error is thrown", async () => {
  const { deps } = setup(
    ["anthropic", "openai"],
    new Response("x", { status: 500 }),
    completion("nope"),
  );
  const err = await failure(() => callAi(TASK, CALL, deps));
  assertEquals([err.code, err.status], ["upstream", 500]);
  assertStringIncludes(err.message, "Anthropic");
});

Deno.test("backup: a bad request isn't tried anywhere", async () => {
  const { deps, requests } = setup(["anthropic", "openai"]);
  const err = await failure(() => callAi(TASK, { ...CALL, input: " " }, deps));
  assertEquals(err.code, "bad_request");
  assertEquals(requests.length, 0);
});

Deno.test("backup: a photo only Gemini can't take goes to the next provider", async () => {
  const input = [{
    type: "image" as const,
    url: "https://example.supabase.co/r.jpg",
  }];
  const tooBig = () =>
    new Response(new Uint8Array(10 * 1024 * 1024 + 1), {
      headers: { "content-type": "image/jpeg" },
    });
  const { deps, requests } = setup(
    ["anthropic", "gemini", "openai"],
    new Response("down", { status: 503 }),
    tooBig(),
    completion(VALID),
  );
  const result = await callAi(TASK, { ...CALL, input }, deps);
  assertEquals(result.provider, "openai");
  assertEquals(requests.at(-1)!.url, OPENAI_API_URL);

  // With nobody else to ask, the app still learns what's wrong.
  const alone = setup(["gemini"], tooBig());
  const err = await failure(() => callAi(TASK, { ...CALL, input }, alone.deps));
  assertEquals([err.code, err.message], [
    "bad_request",
    "A photo is over 10 MB",
  ]);
});

Deno.test("audio: goes to Meta wherever it is in the list; without Meta it's a config error", async () => {
  const input = [
    { type: "audio" as const, base64: "UklGRg==", format: "wav" as const },
  ];
  const withMeta = setup(["anthropic", "meta"], completion(VALID));
  const result = await callAi(TASK, { ...CALL, input }, withMeta.deps);
  assertEquals([result.provider, result.model], ["meta", "muse-spark-1.2"]);

  const without = setup(["anthropic", "openai"]);
  const err = await failure(() =>
    callAi(TASK, { ...CALL, input }, without.deps)
  );
  assertEquals(err.code, "config");
  assertEquals(without.requests.length, 0);
});

// --- Keys ---

Deno.test("keys: never in errors, logs or usage rows, even when a provider echoes them", async () => {
  const logged: unknown[] = [];
  const original = {
    warn: console.warn,
    error: console.error,
    log: console.log,
  };
  console.warn = console.error = console.log = (...args: unknown[]) => {
    logged.push(...args);
  };
  try {
    for (const provider of ["anthropic", "openai", "gemini", "meta"] as const) {
      const { apiKey } = TARGETS[provider];
      for (const status of [400, 401, 403, 500]) {
        const { deps, rows } = setup(
          [provider, provider],
          new Response(`Incorrect API key provided: ${apiKey}`, { status }),
          new Response(`Incorrect API key provided: ${apiKey}`, { status }),
        );
        const err = await failure(() => callAi(TASK, CALL, deps));
        const seen = Deno.inspect([err, err.details, err.stack, rows, logged], {
          depth: 10,
          strAbbreviateSize: 100_000,
        });
        assertEquals(seen.includes(apiKey), false, `${provider} ${status}`);
      }
    }
  } finally {
    Object.assign(console, original);
  }
  assert(logged.length > 0);
});
