// Which providers answer a task, in order: the admin's settings from the
// database (decisions 0008 and 0009), or the keys in the environment when
// nothing is set there.
import { backendAccess, type Env } from "../supabase-keys.ts";
import {
  CATALOGUE,
  DEFAULT_ORDER,
  defaultModel,
  isListedModel,
  isProvider,
  type Provider,
  taskGroup,
} from "./models.ts";

/** One provider that can answer, with its model and key. */
export interface Target {
  provider: Provider;
  model: string;
  apiKey: string;
}

/** What `ai_routes()` returns. */
interface Settings {
  /** Providers in use, the primary first. */
  providers: Target[];
  /** Task group → the provider that goes first for it. */
  tasks: Record<string, Provider>;
}

/** A change on the admin website reaches every running function within this time. */
export const SETTINGS_TTL_MS = 60_000;
/** Until the first successful read, a failed one is tried again after this. */
export const SETTINGS_RETRY_MS = 2_000;
const SETTINGS_TIMEOUT_MS = 5_000;

export interface TargetLoaderOptions {
  fetch?: typeof fetch;
  env?: Env;
  now?: () => number;
}

/**
 * Makes the function that finds a task's providers. It keeps the settings for
 * a minute. When they can't be read it uses the last ones it had, however old,
 * and before the first successful read the environment's keys: a database
 * hiccup must not stop every AI feature. Without those keys there's nothing to
 * fall back on, so every call tries to read the settings again.
 */
export function targetLoader(
  options: TargetLoaderOptions = {},
): (taskName: string) => Promise<Target[]> {
  const env = options.env ?? ((name: string) => Deno.env.get(name));
  const now = options.now ?? Date.now;
  let cached: Settings | null = null;
  let nextRead = -Infinity;

  return async (taskName) => {
    if (now() >= nextRead) {
      try {
        cached = await readSettings(options.fetch ?? fetch, env);
        nextRead = now() + SETTINGS_TTL_MS;
      } catch (err) {
        console.error("[ai] couldn't read the AI settings", err);
        nextRead = now() +
          (cached
            ? SETTINGS_TTL_MS
            : envTargets(env).length > 0
            ? SETTINGS_RETRY_MS
            : 0);
      }
    }
    if (!cached || cached.providers.length === 0) return envTargets(env);
    const group = taskGroup(taskName);
    const first = group ? cached.tasks[group] : undefined;
    return [
      ...cached.providers.filter((t) => t.provider === first),
      ...cached.providers.filter((t) => t.provider !== first),
    ];
  };
}

/** The default order, with the providers whose key is a backend secret. */
export function envTargets(env: Env): Target[] {
  return DEFAULT_ORDER.flatMap((provider) => {
    const apiKey = env(CATALOGUE[provider].envKey);
    return apiKey ? [{ provider, model: defaultModel(provider), apiKey }] : [];
  });
}

async function readSettings(
  fetchFn: typeof fetch,
  env: Env,
): Promise<Settings> {
  const { url, headers } = backendAccess(env);
  const res = await fetchFn(`${url}/rest/v1/rpc/ai_routes`, {
    method: "POST",
    headers,
    body: "{}",
    signal: AbortSignal.timeout(SETTINGS_TIMEOUT_MS),
  });
  if (!res.ok) {
    await res.body?.cancel();
    throw new Error(`ai_routes failed: HTTP ${res.status}`);
  }
  const body = await res.json() as {
    providers?: { provider?: unknown; model?: unknown; api_key?: unknown }[];
    tasks?: Record<string, unknown>;
  };
  const providers: Target[] = [];
  for (const row of body.providers ?? []) {
    if (!isProvider(row.provider)) {
      console.error(`[ai] skipping unknown provider ${row.provider}`);
      continue;
    }
    // Nothing chosen: the default model. No key saved: the backend secret.
    const model = row.model ?? defaultModel(row.provider);
    const apiKey = row.api_key ?? env(CATALOGUE[row.provider].envKey);
    if (
      !isListedModel(row.provider, model) || typeof apiKey !== "string" ||
      !apiKey
    ) {
      // Never log the row: it has the key.
      console.error(
        `[ai] skipping ${row.provider}: ${
          apiKey ? `model ${model} isn't in the list` : "no key"
        }`,
      );
      continue;
    }
    providers.push({ provider: row.provider, model: model as string, apiKey });
  }
  const tasks: Record<string, Provider> = {};
  for (const [group, provider] of Object.entries(body.tasks ?? {})) {
    if (isProvider(provider)) tasks[group] = provider;
  }
  return { providers, tasks };
}

/** Shared by every call in this function instance, so the cache works. */
export const loadTargets = targetLoader();
