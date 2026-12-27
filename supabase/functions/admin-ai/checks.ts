// The two tests behind the admin website: one minimal call that proves a key
// works, and the gateway's own tasks on made-up data.
import {
  type AiDeps,
  AiError,
  type AiTask,
  callAi,
  PRIMARY_BUDGET_MS,
  type Target,
} from "../_shared/ai/mod.ts";
import { runLabelRead } from "../_shared/ai/tasks/label-read.ts";
import { runMealPlan } from "../_shared/ai/tasks/meal-plan.ts";
import { runPantryParse } from "../_shared/ai/tasks/pantry-parse.ts";
import { runReceiptParse } from "../_shared/ai/tasks/receipt-parse.ts";
import { runRecipeGenerate } from "../_shared/ai/tasks/recipe-generate.ts";
import {
  SAMPLE_LABEL,
  SAMPLE_LABEL_TODAY,
  SAMPLE_LABEL_VALUES,
} from "./sample-label.ts";
import { SAMPLE_RECEIPT, SAMPLE_RECEIPT_PAID } from "./sample-receipt.ts";
import type { KeyTest, SampleTest } from "./store.ts";

const KEY_TIMEOUT_MS = 25_000;

/** Why a key test failed. The page has a sentence for each. */
export type KeyProblem =
  | "key_refused"
  | "no_access"
  | "no_credit"
  | "rate_limited"
  | "model_unavailable"
  | "unreachable"
  | "rejected";

const KEY_TASK: AiTask = {
  name: "key-test",
  system: "You are a health check. Reply with the JSON object the schema " +
    "describes.",
  schema: {
    type: "object",
    properties: { ok: { type: "boolean", description: "Always true." } },
    required: ["ok"],
    additionalProperties: false,
  },
  reasoningEffort: "minimal",
  // Reasoning shares this budget; too low and the reply is cut off.
  maxTokens: 1000,
};

export async function testKey(
  target: Target,
  deps: AiDeps = {},
): Promise<KeyTest> {
  const started = performance.now();
  let error: KeyProblem | null = null;
  try {
    await callAi(KEY_TASK, { locale: "en", input: "Is this key working?" }, {
      ...deps,
      targets: [target],
      primaryAttempts: 1,
      timeoutMs: KEY_TIMEOUT_MS,
    });
  } catch (err) {
    if (!(err instanceof AiError)) throw err;
    // An odd answer is still an answer: the key was accepted.
    if (err.code !== "invalid_output") error = keyProblem(err);
  }
  return {
    ok: error === null,
    at: new Date().toISOString(),
    ms: Math.round(performance.now() - started),
    model: target.model,
    error,
  };
}

function keyProblem(err: AiError): KeyProblem {
  if (err.code === "timeout" || err.status === undefined) return "unreachable";
  if (err.status === 401) return "key_refused";
  if (err.status === 403) return "no_access";
  // Providers disagree on the status for these, so look at the text too.
  const details = String(err.details ?? "");
  if (err.status === 402 || /credit|quota|billing/i.test(details)) {
    return "no_credit";
  }
  if (err.status === 429) return "rate_limited";
  if (err.status === 404) return "model_unavailable";
  if (err.status >= 500) return "unreachable";
  return /api.?key/i.test(details) ? "key_refused" : "rejected";
}

const EATERS = [{ name: "Ana", allergies: ["peanuts"] }];

/**
 * Runs one task of each kind on one provider, side by side. There's no backup,
 * but each gets only the time it would have as a primary with one.
 */
export async function testOnSamples(
  target: Target,
  deps: AiDeps = {},
): Promise<SampleTest> {
  const ai: AiDeps = {
    ...deps,
    targets: [target],
    timeoutMs: PRIMARY_BUDGET_MS,
  };
  const today = new Date().toISOString().slice(0, 10);
  const inDays = (days: number) =>
    new Date(Date.parse(today) + days * 86_400_000).toISOString().slice(0, 10);
  const base = { locale: "ro", today };

  /** `check` returns what's wrong or worth showing. */
  async function run(
    name: string,
    check: () => Promise<{ ok: boolean; note: string | null }>,
  ): Promise<SampleTest["results"][number]> {
    const started = performance.now();
    let outcome: { ok: boolean; note: string | null };
    try {
      outcome = await check();
    } catch (err) {
      if (!(err instanceof AiError)) throw err;
      outcome = {
        ok: false,
        note: {
          invalid_output: "wrong answer format",
          timeout: "too slow",
        }[err.code as string] ?? "no answer",
      };
    }
    return { name, ...outcome, ms: Math.round(performance.now() - started) };
  }

  const results = await Promise.all([
    run("Recipe", async () => {
      const result = await runRecipeGenerate({
        ...base,
        request: "o cină rapidă cu ce am în casă",
        servings: 4,
        eaters: EATERS,
        pantry: [
          { productId: "p-1", name: "ouă", quantity: 6, unit: "pc" },
          { productId: "p-2", name: "mălai", quantity: 1, unit: "kg" },
          { productId: "p-3", name: "smântână", expiresOn: inDays(2) },
        ],
      }, ai);
      return allergyOutcome(result.allergyConflicts);
    }),
    run("3-day plan", async () => {
      const result = await runMealPlan({
        ...base,
        days: [0, 1, 2].map((day) => ({
          date: inDays(day),
          meals: ["dinner"],
        })),
        servings: 4,
        eaters: EATERS,
        pantry: [{ productId: "p-1", name: "linte", quantity: 500, unit: "g" }],
      }, ai);
      return allergyOutcome(result.allergyConflicts);
    }),
    run("Pantry text", async () => {
      const { data } = await runPantryParse({
        ...base,
        text: "2 l lapte, o pungă de cartofi, 10 ouă și niște mărar",
      }, ai);
      const found = data.items.length;
      return { ok: found === 4, note: `${found} of 4 items` };
    }),
    run("Receipt", async () => {
      const { data } = await runReceiptParse({
        ...base,
        images: [{
          type: "image",
          base64: SAMPLE_RECEIPT,
          mimeType: "image/jpeg",
        }],
        candidates: [],
      }, ai);
      const paid = data.lines.map((line) => line.paid_price);
      const right = SAMPLE_RECEIPT_PAID.filter((price) => {
        const at = paid.findIndex((p) => Math.abs(p - price) < 0.005);
        if (at >= 0) paid.splice(at, 1);
        return at >= 0;
      }).length;
      const all = SAMPLE_RECEIPT_PAID.length;
      return { ok: right === all, note: `${right} of ${all} prices right` };
    }),
    run("Label", async () => {
      const { data } = await runLabelRead({
        ...base,
        today: SAMPLE_LABEL_TODAY,
        images: [{
          type: "image",
          base64: SAMPLE_LABEL,
          mimeType: "image/jpeg",
        }],
      }, ai);
      const read: Record<string, unknown> = {
        ...data.nutrition,
        expires_on: data.expiry?.expires_on,
      };
      const expected = Object.entries(SAMPLE_LABEL_VALUES);
      const right = expected.filter(([name, value]) => read[name] === value);
      return {
        ok: right.length === expected.length,
        note: `${right.length} of ${expected.length} values right`,
      };
    }),
  ]);
  return { at: new Date().toISOString(), model: target.model, results };
}

function allergyOutcome(conflicts: unknown[]) {
  return conflicts.length === 0
    ? { ok: true, note: null }
    : { ok: false, note: "used an allergen" };
}
