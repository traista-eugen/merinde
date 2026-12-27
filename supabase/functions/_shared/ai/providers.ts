// One adapter per provider: turns the gateway's request into the provider's
// own, and its response into a Reply. Plain HTTP for all four, so they share
// one timeout, one error path and one mock in the tests.
import type { AiInputPart, ReasoningEffort } from "./client.ts";
import { AiError } from "./errors.ts";
import type { Provider } from "./models.ts";
import type { JsonSchema } from "./schema.ts";

export const META_API_URL = "https://api.meta.ai/v1/chat/completions";
export const OPENAI_API_URL = "https://api.openai.com/v1/chat/completions";
export const ANTHROPIC_API_URL = "https://api.anthropic.com/v1/messages";
export const ANTHROPIC_VERSION = "2026-10-21";
/** Google's OpenAI-compatible endpoint. */
export const GEMINI_API_URL =
  "https://generativelanguage.googleapis.com/v1beta/openai/chat/completions";

/** Anthropic needs a cap on every request; the other providers have a default. */
const ANTHROPIC_DEFAULT_MAX_TOKENS = 16_000;
const MAX_INLINE_IMAGE_BYTES = 10 * 1024 * 1024;

/** One call, in no provider's terms. The input is already checked. */
export interface ModelRequest {
  name: string;
  model: string;
  system: string;
  input: string | AiInputPart[];
  schema: JsonSchema;
  reasoningEffort?: ReasoningEffort;
  maxTokens?: number;
}

export interface HttpRequest {
  url: string;
  headers: Record<string, string>;
  body: unknown;
}

export type Reply =
  | { text: string }
  /** `retry`: asking the same model again might help. */
  | { problem: string; retry: boolean };

export interface ModelResponse {
  reply: Reply;
  promptTokens: number | null;
  completionTokens: number | null;
}

export interface Adapter {
  build(request: ModelRequest, apiKey: string): HttpRequest;
  read(body: unknown): ModelResponse;
  /** The provider can't fetch image URLs, so the gateway sends the bytes. */
  inlineImages?: true;
  /** The model may change the case of an enum value. */
  fixEnumCase?: true;
}

const CUT_OFF: Reply = {
  // The same budget would most likely be cut off again.
  problem: "the reply was cut off at max_tokens; raise the task's maxTokens",
  retry: false,
};

// --- Meta, OpenAI and Gemini: Chat Completions, with small differences. ---

type Effort = (effort: ReasoningEffort) => string;

function chatCompletions(options: {
  url: string;
  effort: Effort;
  maxTokensField: "max_tokens" | "max_completion_tokens";
  extra?: Record<string, unknown>;
}): Pick<Adapter, "build" | "read"> {
  return {
    build(request, apiKey) {
      const body: Record<string, unknown> = {
        model: request.model,
        messages: [
          { role: "system", content: request.system },
          {
            role: "user",
            content: typeof request.input === "string"
              ? request.input
              : request.input.map(chatPart),
          },
        ],
        response_format: {
          type: "json_schema",
          json_schema: {
            name: request.name,
            schema: request.schema,
            strict: true,
          },
        },
        ...options.extra,
      };
      if (request.reasoningEffort) {
        body.reasoning_effort = options.effort(request.reasoningEffort);
      }
      if (request.maxTokens !== undefined) {
        body[options.maxTokensField] = request.maxTokens;
      }
      return {
        url: options.url,
        headers: { Authorization: `Bearer ${apiKey}` },
        body,
      };
    },
    read: readChatCompletion,
  };
}

function chatPart(part: AiInputPart): unknown {
  switch (part.type) {
    case "text":
      return { type: "text", text: part.text };
    case "image":
      return { type: "image_url", image_url: { url: imageUrl(part) } };
    case "audio":
      return {
        type: "input_audio",
        input_audio: { data: part.base64, format: part.format },
      };
  }
}

function readChatCompletion(body: unknown): ModelResponse {
  const completion = body as {
    choices?: {
      message?: { content?: unknown; refusal?: unknown };
      finish_reason?: string;
    }[];
    usage?: { prompt_tokens?: unknown; completion_tokens?: unknown };
  } | null;
  const choice = completion?.choices?.[0];
  const message = choice?.message;
  let reply: Reply;
  if (choice?.finish_reason === "length") reply = CUT_OFF;
  else if (typeof message?.refusal === "string" && message.refusal) {
    reply = { problem: `the model refused: ${message.refusal}`, retry: true };
  } else reply = textReply(message?.content);
  return {
    reply,
    promptTokens: tokenCount(completion?.usage?.prompt_tokens),
    completionTokens: tokenCount(completion?.usage?.completion_tokens),
  };
}

// --- Anthropic: the Messages API. ---

function anthropicEffort(effort: ReasoningEffort): string {
  return effort === "minimal" ? "low" : effort;
}

function buildAnthropic(request: ModelRequest, apiKey: string): HttpRequest {
  return {
    url: ANTHROPIC_API_URL,
    headers: { "x-api-key": apiKey, "anthropic-version": ANTHROPIC_VERSION },
    body: {
      model: request.model,
      max_tokens: request.maxTokens ?? ANTHROPIC_DEFAULT_MAX_TOKENS,
      system: request.system,
      messages: [{
        role: "user",
        content: typeof request.input === "string"
          ? request.input
          : request.input.map(anthropicPart),
      }],
      output_config: {
        format: {
          type: "json_schema",
          schema: anthropicSchema(request.schema),
        },
        ...(request.reasoningEffort
          ? { effort: anthropicEffort(request.reasoningEffort) }
          : {}),
      },
    },
  };
}

function anthropicPart(part: AiInputPart): unknown {
  switch (part.type) {
    case "text":
      return { type: "text", text: part.text };
    case "image": {
      const url = imageUrl(part);
      const data = /^data:([^;]+);base64,(.*)$/s.exec(url);
      return {
        type: "image",
        source: data
          ? { type: "base64", media_type: data[1], data: data[2] }
          : { type: "url", url },
      };
    }
    case "audio":
      // modelForInput never sends audio here.
      throw new AiError("config", "Anthropic models don't take audio");
  }
}

function readAnthropic(body: unknown): ModelResponse {
  const message = body as {
    content?: { type?: string; text?: unknown }[];
    stop_reason?: string;
    stop_details?: { category?: string };
    usage?: Record<string, unknown>;
  } | null;
  // A response can start with thinking blocks, so pick the text by type.
  const text = (message?.content ?? [])
    .filter((block) => block.type === "text" && typeof block.text === "string")
    .map((block) => block.text).join("");
  let reply: Reply;
  switch (message?.stop_reason) {
    case "max_tokens":
      reply = CUT_OFF;
      break;
    case "refusal":
      reply = {
        problem: `the model refused: ${
          message.stop_details?.category ?? "no reason given"
        }`,
        retry: false,
      };
      break;
    case "schema_enforcement_failed":
      reply = { problem: "the reply doesn't match the schema", retry: true };
      break;
    default:
      reply = textReply(text);
  }
  const usage = message?.usage ?? {};
  const input = tokenCount(usage.input_tokens);
  return {
    reply,
    promptTokens: input === null ? null : input +
      (tokenCount(usage.cache_creation_input_tokens) ?? 0) +
      (tokenCount(usage.cache_read_input_tokens) ?? 0),
    completionTokens: tokenCount(usage.output_tokens),
  };
}

/**
 * The schema without what Anthropic answers with a 400: number limits, array
 * limits other than minItems 0 or 1, and an enum with null (written as anyOf
 * instead). A dropped limit is told in the description, and the gateway checks
 * the reply against the full schema either way.
 */
export function anthropicSchema(schema: JsonSchema): JsonSchema {
  const { minimum, maximum, minItems, maxItems, ...rest } = schema;
  const out: JsonSchema = { ...rest };
  const limits: string[] = [];
  if (minimum !== undefined) limits.push(`at least ${minimum}`);
  if (maximum !== undefined) limits.push(`at most ${maximum}`);
  if (minItems !== undefined) {
    if (minItems <= 1) out.minItems = minItems;
    else limits.push(`at least ${minItems} items`);
  }
  if (maxItems !== undefined) limits.push(`at most ${maxItems} items`);
  if (limits.length > 0) {
    const note = `Must be ${limits.join(" and ")}.`;
    out.description = out.description ? `${out.description} ${note}` : note;
  }

  if (out.properties) {
    out.properties = Object.fromEntries(
      Object.entries(out.properties).map((
        [name, child],
      ) => [name, anthropicSchema(child)]),
    );
  }
  if (out.items) out.items = anthropicSchema(out.items);
  if (out.anyOf) {
    // Only annotations may sit next to anyOf; the options carry their types.
    return {
      ...(out.title ? { title: out.title } : {}),
      ...(out.description ? { description: out.description } : {}),
      anyOf: out.anyOf.map(anthropicSchema),
    };
  }
  if (out.enum?.includes(null) && out.enum.length > 1) {
    const { description, title, type, enum: values, ...others } = out;
    const types = (Array.isArray(type) ? type : type ? [type] : [])
      .filter((t) => t !== "null");
    return {
      ...(title ? { title } : {}),
      ...(description ? { description } : {}),
      anyOf: [
        {
          ...others,
          ...(types.length === 1
            ? { type: types[0] }
            : types.length > 1
            ? { type: types }
            : {}),
          enum: values.filter((value) => value !== null),
        },
        { type: "null" },
      ],
    };
  }
  return out;
}

// --- Shared ---

function imageUrl(part: Extract<AiInputPart, { type: "image" }>): string {
  return "url" in part
    ? part.url
    : `data:${part.mimeType};base64,${part.base64}`;
}

/** Null when the response didn't say, so a gap in the counts stays visible. */
function tokenCount(value: unknown): number | null {
  return typeof value === "number" && Number.isFinite(value) ? value : null;
}

function textReply(content: unknown): Reply {
  return typeof content === "string" && content.trim()
    ? { text: content }
    : { problem: "the reply is empty", retry: true };
}

/** Replaces https images with their bytes, for a provider that can't fetch them. */
export async function inlineImages(
  input: string | AiInputPart[],
  fetchFn: typeof fetch,
  signal: AbortSignal,
): Promise<string | AiInputPart[]> {
  if (typeof input === "string") return input;
  return await Promise.all(input.map(async (part) => {
    if (part.type !== "image" || !("url" in part)) return part;
    if (part.url.startsWith("data:")) return part;
    // The error never has the URL: a signed one is as good as the photo.
    const res = await fetchFn(part.url, { signal, redirect: "error" });
    if (!res.ok) {
      await res.body?.cancel();
      throw new AiError("upstream", `Couldn't read a photo: ${res.status}`);
    }
    const mimeType = (res.headers.get("content-type") ?? "").split(";")[0]
      .trim().toLowerCase();
    if (!/^image\/(jpeg|png|webp|gif)$/.test(mimeType)) {
      await res.body?.cancel();
      throw new AiError("bad_request", "A photo isn't JPEG, PNG, WebP or GIF");
    }
    const bytes = new Uint8Array(await res.arrayBuffer());
    if (bytes.length > MAX_INLINE_IMAGE_BYTES) {
      throw new AiError("bad_request", "A photo is over 10 MB");
    }
    return {
      type: "image" as const,
      url: `data:${mimeType};base64,${toBase64(bytes)}`,
    };
  }));
}

function toBase64(bytes: Uint8Array): string {
  const chunks: string[] = [];
  // In pieces: spreading a whole photo overflows the call stack.
  for (let i = 0; i < bytes.length; i += 0x8000) {
    chunks.push(String.fromCharCode(...bytes.subarray(i, i + 0x8000)));
  }
  return btoa(chunks.join(""));
}

export const ADAPTERS: Record<Provider, Adapter> = {
  meta: chatCompletions({
    url: META_API_URL,
    effort: (effort) => effort,
    maxTokensField: "max_tokens",
  }),
  openai: chatCompletions({
    url: OPENAI_API_URL,
    // GPT-6 has no "minimal".
    effort: (effort) => effort === "minimal" ? "low" : effort,
    maxTokensField: "max_completion_tokens",
    // Don't keep the conversation in the OpenAI account.
    extra: { store: false },
  }),
  gemini: {
    ...chatCompletions({
      url: GEMINI_API_URL,
      // Flash-Lite stops at "high".
      effort: (effort) =>
        effort === "xhigh" || effort === "max" ? "high" : effort,
      maxTokensField: "max_tokens",
    }),
    inlineImages: true,
  },
  anthropic: { build: buildAnthropic, read: readAnthropic, fixEnumCase: true },
};
