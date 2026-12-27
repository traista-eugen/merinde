import { AiError } from "./errors.ts";
import {
  assertAllowedModel,
  CATALOGUE,
  defaultModel,
  modelForInput,
  type Provider,
} from "./models.ts";
import {
  ADAPTERS,
  inlineImages,
  type ModelRequest,
  type ModelResponse,
} from "./providers.ts";
import {
  fixEnumCase,
  type JsonSchema,
  schemaProblems,
  validate,
} from "./schema.ts";
import { loadTargets, type Target } from "./targets.ts";
import {
  type AiUsageRow,
  supabaseUsageSink,
  USAGE_TIMEOUT_MS,
  type UsageSink,
} from "./usage.ts";

/** The primary's first try plus one retry when the reply doesn't match the schema. */
const PRIMARY_ATTEMPTS = 2;
/** For all attempts together: an edge function request gets about 150 s. */
const DEFAULT_TIMEOUT_MS = 120_000;
/** A provider with another one behind it stops here, so the next has time to answer. */
const SHARE_BEFORE_BACKUP = 0.6;
/** What a primary with a backup gets for its answer, retry included. */
export const PRIMARY_BUDGET_MS = DEFAULT_TIMEOUT_MS * SHARE_BEFORE_BACKUP;
/** With less than this share of the time left, a backup isn't worth starting. */
const MIN_SHARE_LEFT = 0.05;
const MAX_IMAGES = 50;
const IMAGE_DATA_URL = /^data:image\/(jpeg|png|webp|gif);base64,./;

export type ReasoningEffort =
  | "minimal"
  | "low"
  | "medium"
  | "high"
  | "xhigh"
  | "max";

/** What one edge function asks the model to do. */
export interface AiTask {
  /** The edge function's name: logged as `ai_usage.function` and sent as the schema name. */
  name: string;
  /** Fixed instructions. Keep them identical between calls so the prompt cache hits. */
  system: string;
  /** The reply's shape; see schema.ts for the keywords allowed. */
  schema: JsonSchema;
  /** Omit to let the model choose. */
  reasoningEffort?: ReasoningEffort;
  /**
   * Caps reasoning plus visible output tokens. A reply cut off at this cap
   * fails without a retry, so leave room for reasoning.
   */
  maxTokens?: number;
}

export type ImageType = "image/jpeg" | "image/png" | "image/webp" | "image/gif";

export type AiInputPart =
  | { type: "text"; text: string }
  /** An https URL, e.g. a signed Storage URL, or a data URL. */
  | { type: "image"; url: string }
  /** No HEIC: the app converts photos to JPEG first. */
  | { type: "image"; base64: string; mimeType: ImageType }
  | { type: "audio"; base64: string; format: "wav" | "mp3" };

export interface AiCall {
  /** The app's language, e.g. "ro", "en" or "ro-RO" (decision 0006). */
  locale: string;
  input: string | AiInputPart[];
  /** Logged with the usage; null for calls outside a household. */
  householdId?: string | null;
}

export interface AiDeps {
  fetch?: typeof fetch;
  /**
   * The providers to try, in order. Defaults to the admin's settings, then to
   * the keys in the environment (targets.ts).
   */
  targets?: Target[];
  /** Shorthand for tests: Meta's default model with this key, and no backup. */
  apiKey?: string;
  /** Defaults to inserting into `ai_usage`. */
  usageSink?: UsageSink;
  /** How long the answer waits for the usage sink before giving up on it. */
  usageTimeoutMs?: number;
  timeoutMs?: number;
  /** 1 turns the primary's retry off, for testing a key. */
  primaryAttempts?: number;
}

export interface AiResult<T> {
  data: T;
  provider: Provider;
  model: string;
  /** Over all providers. */
  attempts: number;
  /** Summed over all attempts; null if any attempt's response had no count. */
  usage: { prompt_tokens: number | null; completion_tokens: number | null };
}

/**
 * Runs one task on the primary provider and returns the reply, checked
 * against the task's schema. The primary gets one retry when its reply doesn't
 * match (but not when it was cut off at max_tokens). If it still has no valid
 * answer, is down or refuses the key, each backup gets one try while time is
 * left. Logs usage for every API call, failed ones included.
 *
 * The caller vouches that `T` matches `task.schema`.
 */
export async function callAi<T>(
  task: AiTask,
  call: AiCall,
  deps: AiDeps = {},
): Promise<AiResult<T>> {
  checkTask(task);
  checkInput(call.input);
  const hasAudio = Array.isArray(call.input) &&
    call.input.some((part) => part.type === "audio");
  const request: Omit<ModelRequest, "model"> = {
    name: task.name,
    // Fixed text first, so repeated calls pay the cached input rate.
    system: `${task.system}\n\n${languageInstruction(call.locale)}`,
    input: call.input,
    schema: task.schema,
    reasoningEffort: task.reasoningEffort,
    maxTokens: task.maxTokens,
  };

  const targets = await usableTargets(task, hasAudio, deps);
  const sink = deps.usageSink ?? supabaseUsageSink();
  const usageTimeoutMs = deps.usageTimeoutMs ?? USAGE_TIMEOUT_MS;
  const timeoutMs = deps.timeoutMs ?? DEFAULT_TIMEOUT_MS;
  const deadline = performance.now() + timeoutMs;
  const usage: AiResult<T>["usage"] = {
    prompt_tokens: 0,
    completion_tokens: 0,
  };
  let attempts = 0;
  let firstError: AiError | undefined;

  for (const [index, target] of targets.entries()) {
    const left = deadline - performance.now();
    if (index > 0 && left < timeoutMs * MIN_SHARE_LEFT) break;
    const budget = index < targets.length - 1
      ? left * SHARE_BEFORE_BACKUP
      : left;
    try {
      const data = await askProvider(
        { ...request, model: target.model },
        target,
        {
          hasAudio,
          maxAttempts: index === 0
            ? deps.primaryAttempts ?? PRIMARY_ATTEMPTS
            : 1,
          budgetMs: Math.max(1, Math.round(budget)),
          fetch: deps.fetch ?? fetch,
          onCall: async (made) => {
            attempts++;
            // A call without a response used no tokens we know of.
            if (made.answered) {
              usage.prompt_tokens = sum(
                usage.prompt_tokens,
                made.row.prompt_tokens,
              );
              usage.completion_tokens = sum(
                usage.completion_tokens,
                made.row.completion_tokens,
              );
            }
            await logUsage(
              sink,
              { household_id: call.householdId ?? null, ...made.row },
              usageTimeoutMs,
            );
          },
        },
      );
      return {
        data: data as T,
        provider: target.provider,
        model: target.model,
        attempts,
        usage,
      };
    } catch (err) {
      // A refused model must never be worked around quietly. Input that's bad
      // for every provider was refused before the loop, so a `bad_request`
      // here is about this provider only: Gemini and a photo we can't inline.
      if (!(err instanceof AiError) || err.code === "model_refused") throw err;
      firstError ??= err;
      if (index < targets.length - 1) {
        console.warn(
          `[ai] ${task.name}: ${target.provider} failed (${err.code}: ${err.message}); trying ${
            targets[index + 1].provider
          }`,
        );
      }
    }
  }
  // The primary's error says why we needed a backup at all.
  throw firstError!;
}

/** Throws `config` for a task the gateway can't send. */
function checkTask(task: AiTask): void {
  const problems = schemaProblems(task.schema);
  if (!/^[a-zA-Z0-9_-]{1,64}$/.test(task.name)) {
    problems.unshift(
      `task name "${task.name}" must be 1–64 letters, digits, _ or -`,
    );
  }
  if (
    task.maxTokens !== undefined &&
    !(Number.isInteger(task.maxTokens) && task.maxTokens > 0)
  ) {
    problems.push(
      `maxTokens must be a positive integer, not ${task.maxTokens}`,
    );
  }
  if (problems.length > 0) {
    throw new AiError(
      "config",
      `Task ${task.name} can't be sent: ${problems.join("; ")}`,
    );
  }
}

/** The providers that have a key and can read this input, with the model each will use. */
async function usableTargets(
  task: AiTask,
  hasAudio: boolean,
  deps: AiDeps,
): Promise<Target[]> {
  const all = deps.targets ??
    (deps.apiKey !== undefined
      ? [{
        provider: "meta" as const,
        model: defaultModel("meta"),
        apiKey: deps.apiKey,
      }]
      : await loadTargets(task.name));
  const usable = all.flatMap((target) => {
    const model = modelForInput(target.provider, target.model, hasAudio);
    return target.apiKey && model ? [{ ...target, model }] : [];
  });
  if (usable.length === 0) {
    throw new AiError(
      "config",
      hasAudio && all.some((target) => target.apiKey)
        ? `Task ${task.name}: no AI provider in use takes audio`
        : "No AI provider has a key",
    );
  }
  return usable;
}

interface CallMade {
  row: Omit<AiUsageRow, "household_id">;
  /** False when the provider never sent a usable HTTP response. */
  answered: boolean;
}

/** Asks one provider, up to `maxAttempts` times, for a reply that fits the schema. */
async function askProvider(
  request: ModelRequest,
  target: Target,
  options: {
    hasAudio: boolean;
    maxAttempts: number;
    budgetMs: number;
    fetch: typeof fetch;
    onCall: (made: CallMade) => Promise<void>;
  },
): Promise<unknown> {
  // Before anything leaves, the photos of an inlined request included.
  assertAllowedModel(target.provider, target.model, options.hasAudio);
  const adapter = ADAPTERS[target.provider];
  const abort = new AbortController();
  const timer = setTimeout(() => abort.abort(), options.budgetMs);
  try {
    if (adapter.inlineImages) {
      request = {
        ...request,
        input: await readPhotos(request, options, abort.signal),
      };
    }
    for (let attempt = 1;; attempt++) {
      const started = performance.now();
      const row = (ok: boolean, response?: ModelResponse): CallMade => ({
        row: {
          function: request.name,
          provider: target.provider,
          model: request.model,
          ok,
          duration_ms: Math.round(performance.now() - started),
          prompt_tokens: response?.promptTokens ?? null,
          completion_tokens: response?.completionTokens ?? null,
        },
        answered: response !== undefined,
      });
      let response: ModelResponse;
      try {
        response = adapter.read(
          await post(request, target, options, abort.signal),
        );
      } catch (err) {
        await options.onCall(row(false));
        throw err;
      }
      const reply = checkReply(response, request.schema, adapter.fixEnumCase);
      await options.onCall(row("data" in reply, response));
      if ("data" in reply) return reply.data;

      console.warn(
        `[ai] ${request.name}: invalid reply from ${target.provider} on attempt ${attempt}: ${reply.problem}`,
      );
      if (!reply.retry || attempt >= options.maxAttempts) {
        throw new AiError(
          "invalid_output",
          `${request.name}: invalid reply after ${attempt} ${
            attempt === 1 ? "attempt" : "attempts"
          }: ${reply.problem}`,
        );
      }
    }
  } finally {
    clearTimeout(timer);
  }
}

async function readPhotos(
  request: ModelRequest,
  options: { fetch: typeof fetch },
  signal: AbortSignal,
): Promise<ModelRequest["input"]> {
  try {
    return await inlineImages(request.input, options.fetch, signal);
  } catch (err) {
    if (err instanceof AiError) throw err;
    throw new AiError(
      signal.aborted ? "timeout" : "upstream",
      "Couldn't read a photo",
    );
  }
}

function sum(a: number | null, b: number | null): number | null {
  return a === null || b === null ? null : a + b;
}

/** The only place that sends a request to an AI provider. */
async function post(
  request: ModelRequest,
  target: Target,
  options: { hasAudio: boolean; budgetMs: number; fetch: typeof fetch },
  signal: AbortSignal,
): Promise<unknown> {
  assertAllowedModel(target.provider, request.model, options.hasAudio);
  const api = `The ${CATALOGUE[target.provider].label} API`;
  const timeout = () =>
    new AiError(
      "timeout",
      `${api} didn't answer within ${options.budgetMs} ms`,
    );
  const http = ADAPTERS[target.provider].build(request, target.apiKey);
  let res: Response;
  try {
    res = await options.fetch(http.url, {
      method: "POST",
      headers: { "Content-Type": "application/json", ...http.headers },
      body: JSON.stringify(http.body),
      signal,
    });
  } catch (err) {
    if (signal.aborted) throw timeout();
    throw new AiError("upstream", `Couldn't reach ${api}`, err);
  }
  if (!res.ok) {
    const body = await res.text().catch(() => "");
    // A refused key can come back in the message, sometimes partly masked, and
    // the details go to the logs.
    const details = res.status === 401 || res.status === 403
      ? undefined
      : body.replaceAll(target.apiKey, "[key]").slice(0, 1000);
    throw new AiError(
      "upstream",
      `${api} returned HTTP ${res.status}`,
      details,
      res.status,
    );
  }
  try {
    return await res.json();
  } catch (err) {
    if (signal.aborted) throw timeout();
    throw new AiError(
      "upstream",
      `${api} returned a body that isn't JSON`,
      err,
    );
  }
}

function checkReply(
  response: ModelResponse,
  schema: JsonSchema,
  fixCase = false,
): { data: unknown } | { problem: string; retry: boolean } {
  const { reply } = response;
  if ("problem" in reply) return reply;
  let data: unknown;
  try {
    data = JSON.parse(reply.text);
  } catch {
    return { problem: "the reply isn't valid JSON", retry: true };
  }
  if (fixCase) data = fixEnumCase(schema, data);
  const errors = validate(schema, data);
  if (errors.length > 0) {
    return { problem: errors.slice(0, 10).join("; "), retry: true };
  }
  return { data };
}

/**
 * Waits at most `timeoutMs` for the sink, so a slow, hanging or failing
 * insert never costs the user an answer that's already valid.
 */
async function logUsage(
  sink: UsageSink,
  row: AiUsageRow,
  timeoutMs: number,
): Promise<void> {
  let timer: ReturnType<typeof setTimeout> | undefined;
  const logged = Promise.resolve()
    .then(() => sink(row))
    .catch((err) => console.error("[ai] couldn't log usage", row, err));
  const gaveUp = new Promise<"gave up">((resolve) => {
    timer = setTimeout(() => resolve("gave up"), timeoutMs);
  });
  try {
    if (await Promise.race([logged, gaveUp]) === "gave up") {
      console.error(`[ai] usage log took over ${timeoutMs} ms; moving on`, row);
    }
  } finally {
    clearTimeout(timer);
  }
}

/** Throws `bad_request` for input no provider can take. */
function checkInput(input: string | AiInputPart[]): void {
  if (typeof input === "string" ? !input.trim() : !input?.length) {
    throw new AiError("bad_request", "The input is empty");
  }
  if (typeof input === "string") return;
  if (!Array.isArray(input)) {
    throw new AiError("bad_request", "The input is empty");
  }
  if (input.filter((part) => part.type === "image").length > MAX_IMAGES) {
    throw new AiError("bad_request", `At most ${MAX_IMAGES} images per call`);
  }
  input.forEach(checkPart);
}

function checkPart(part: AiInputPart): void {
  switch (part.type) {
    case "text":
      return;
    case "image": {
      const url = "url" in part
        ? part.url
        : `data:${part.mimeType};base64,${part.base64}`;
      if (!url.startsWith("https://") && !IMAGE_DATA_URL.test(url)) {
        throw new AiError(
          "bad_request",
          "Images must be an https URL or base64 JPEG, PNG, WebP or GIF",
        );
      }
      return;
    }
    case "audio":
      if (!part.base64 || !["wav", "mp3"].includes(part.format)) {
        throw new AiError("bad_request", "Audio must be base64 WAV or MP3");
      }
      return;
    default:
      throw new AiError(
        "bad_request",
        `Unknown input part type "${(part as { type: unknown }).type}"`,
      );
  }
}

/** Tells the model which language to write in (decision 0006). */
function languageInstruction(locale: unknown): string {
  let tag: string | undefined;
  try {
    if (typeof locale === "string") {
      [tag] = Intl.getCanonicalLocales(locale.replaceAll("_", "-"));
    }
  } catch {
    // Invalid tag: handled below.
  }
  if (!tag) {
    throw new AiError(
      "bad_request",
      `locale ${
        JSON.stringify(locale)
      } isn't a language tag like "ro" or "en-GB"`,
    );
  }
  let language = tag;
  try {
    language = new Intl.DisplayNames(["en"], { type: "language" }).of(tag) ??
      tag;
  } catch {
    // Keep the tag.
  }
  return `Write every human-readable text value in ${language} (${tag}). ` +
    "Keep JSON keys and enum values exactly as the schema defines them.";
}
