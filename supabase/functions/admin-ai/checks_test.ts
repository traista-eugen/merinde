import { assert, assertEquals } from "jsr:@std/assert@^1";
import { FakeTime } from "jsr:@std/testing@^1/time";
import { PRIMARY_BUDGET_MS, type Target } from "../_shared/ai/mod.ts";
import { completion, memorySink } from "../_shared/ai/testing.ts";
import { testOnSamples } from "./checks.ts";
import { SAMPLE_LABEL_VALUES } from "./sample-label.ts";

const TARGET: Target = {
  provider: "openai",
  model: "gpt-6-luna",
  apiKey: "test-key",
};

/** Runs the test with `label` as the answer to the label photo. */
async function labelResult(label: unknown) {
  const { results } = await testOnSamples(TARGET, {
    usageSink: memorySink().sink,
    fetch: ((_url: string, init: RequestInit) => {
      const { name } =
        JSON.parse(String(init.body)).response_format.json_schema;
      return Promise.resolve(
        completion(name === "label-read" ? JSON.stringify(label) : "{}"),
      );
    }) as typeof fetch,
  });
  const { ok, note } = results.find((r) => r.name === "Label")!;
  return { ok, note };
}

Deno.test("samples: the label needs the right date and the column per 100 g", async () => {
  const { expires_on, ...nutrition } = SAMPLE_LABEL_VALUES;
  const right = {
    expiry: { expires_on, kind: "use_by", raw_text: "17.01.2027" },
    nutrition: { per: "100g", ...nutrition },
  };
  assertEquals(await labelResult(right), {
    ok: true,
    note: "7 of 7 values right",
  });
  assertEquals(
    await labelResult({
      expiry: { ...right.expiry, expires_on: "2026-12-20" },
      nutrition: { ...right.nutrition, fat: 5.3 },
    }),
    { ok: false, note: "5 of 7 values right" },
  );
  assertEquals(await labelResult({ expiry: null, nutrition: null }), {
    ok: false,
    note: "0 of 7 values right",
  });
});

Deno.test("samples: as much time as a primary with a backup gets, and no more", async () => {
  assertEquals(PRIMARY_BUDGET_MS, 72_000);
  using time = new FakeTime();
  let done = false;
  const test = testOnSamples(TARGET, {
    usageSink: memorySink().sink,
    fetch: ((_url: string, init: RequestInit) =>
      new Promise((_, reject) =>
        init.signal!.addEventListener("abort", () =>
          reject(new Error("stop")))
      )) as typeof fetch,
  }).finally(() => done = true);
  await time.tickAsync(PRIMARY_BUDGET_MS - 1_000);
  assertEquals(done, false);
  await time.tickAsync(1_000);
  const { results } = await test;
  assert(results.every((r) => !r.ok && r.note === "too slow"));
});
