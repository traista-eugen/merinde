import { AiError } from "./errors.ts";

// Providers, models and prices: docs/ai-models.md, decisions 0003 and 0008.

export const PROVIDERS = ["anthropic", "openai", "gemini", "meta"] as const;
export type Provider = typeof PROVIDERS[number];

export interface ModelInfo {
  id: string;
  label: string;
  /** USD per 1M tokens, standard paid tier. */
  price: { input: number; output: number };
}

export interface ProviderInfo {
  label: string;
  /** The first one is what a new provider starts with. All of them read photos. */
  models: ModelInfo[];
  /** The secret used when no key was saved on the admin website. */
  envKey: string;
}

/** Everything an admin can choose from; the gateway refuses any other model. */
export const CATALOGUE: Record<Provider, ProviderInfo> = {
  anthropic: {
    label: "Anthropic",
    envKey: "ANTHROPIC_API_KEY",
    models: [
      {
        id: "claude-haiku-5-5",
        label: "Claude Haiku 5.5",
        price: { input: 0.10, output: 0.50 },
      },
      {
        id: "claude-sonnet-5-6",
        label: "Claude Sonnet 5.6",
        price: { input: 2, output: 10 },
      },
    ],
  },
  openai: {
    label: "OpenAI",
    envKey: "OPENAI_API_KEY",
    models: [
      {
        id: "gpt-6-luna",
        label: "GPT-6 Luna",
        price: { input: 0.10, output: 0.50 },
      },
      {
        id: "gpt-6.1-terra",
        label: "GPT-6.1 Terra",
        price: { input: 1, output: 5 },
      },
    ],
  },
  gemini: {
    label: "Gemini",
    envKey: "GEMINI_API_KEY",
    models: [
      {
        id: "gemini-3.5-flash-lite",
        label: "Gemini 3.5 Flash-Lite",
        price: { input: 0.30, output: 2.50 },
      },
      {
        id: "gemini-3.1-flash-lite",
        label: "Gemini 3.1 Flash-Lite",
        price: { input: 0.25, output: 1.50 },
      },
    ],
  },
  meta: {
    label: "Meta",
    envKey: "META_API_KEY",
    models: [
      {
        id: "muse-spark-1.3",
        label: "Muse Spark 1.3",
        price: { input: 1.25, output: 4.25 },
      },
    ],
  },
};

/** Audio only: Spark 1.3 doesn't fully support audio yet, and the others aren't set up for it. */
export const AUDIO_MODEL = "muse-spark-1.2";

/**
 * Without settings from the admin website, the first of these with a key in
 * the environment is the primary. Gemini isn't here: its terms exclude apps
 * likely to be used by under-18s, so only an admin can turn it on.
 */
export const DEFAULT_ORDER: Provider[] = ["anthropic", "openai", "meta"];

/** What an admin can send to a different provider, and the tasks behind it. */
export const TASK_GROUPS = {
  recipes: ["recipe-generate", "recipe-edit", "recipe-variant"],
  "meal-plans": ["meal-plan"],
  "pantry-text": ["pantry-parse"],
  receipts: ["receipt-parse"],
  labels: ["label-read"],
} as const satisfies Record<string, readonly string[]>;
export type TaskGroup = keyof typeof TASK_GROUPS;

export function taskGroup(taskName: string): TaskGroup | null {
  for (const [group, tasks] of Object.entries(TASK_GROUPS)) {
    if ((tasks as readonly string[]).includes(taskName)) {
      return group as TaskGroup;
    }
  }
  return null;
}

export function isProvider(value: unknown): value is Provider {
  return PROVIDERS.includes(value as Provider);
}

export function defaultModel(provider: Provider): string {
  return CATALOGUE[provider].models[0].id;
}

export function isListedModel(provider: Provider, model: unknown): boolean {
  return CATALOGUE[provider].models.some((m) => m.id === model);
}

/**
 * The model that gets this input, or null when the provider can't take it:
 * audio goes only to Meta's Spark 1.2.
 */
export function modelForInput(
  provider: Provider,
  model: string,
  hasAudio: boolean,
): string | null {
  if (!hasAudio) return model;
  return provider === "meta" ? AUDIO_MODEL : null;
}

/**
 * The last check before a request leaves. Throws `model_refused` for any
 * -contributor model, because Meta may train on what we send to that tier and
 * we send family receipts and pantry data (decision 0003). Throws `config` for
 * a model that isn't in the catalogue, or an audio model without audio.
 */
export function assertAllowedModel(
  provider: Provider,
  model: string,
  hasAudio: boolean,
): void {
  if (/contributor/i.test(model)) {
    throw new AiError(
      "model_refused",
      `Model "${model}" is the -contributor tier, which Meta may train on; Merinde never uses it (decision 0003)`,
    );
  }
  const allowed = hasAudio
    ? provider === "meta" && model === AUDIO_MODEL
    : isListedModel(provider, model);
  if (!allowed) {
    throw new AiError(
      "config",
      `Model "${model}" isn't allowed for ${
        hasAudio ? "audio" : "text and image"
      } input on ${CATALOGUE[provider].label} (decision 0008)`,
    );
  }
}
