import type { Provider } from "./models.ts";
import { backendAccess, type Env } from "../supabase-keys.ts";

/** One row of the `ai_usage` table; `created_at` is set by the database. */
export interface AiUsageRow {
  household_id: string | null;
  function: string;
  provider: Provider;
  model: string;
  /** False when the call gave no usable answer: an HTTP error, a timeout or an invalid reply. */
  ok: boolean;
  duration_ms: number;
  /** Null when the API response had no count. */
  prompt_tokens: number | null;
  completion_tokens: number | null;
}

export type UsageSink = (row: AiUsageRow) => Promise<void>;

/** The longest a usage insert may hold up an answer. */
export const USAGE_TIMEOUT_MS = 5_000;

export interface SupabaseSinkOptions {
  fetch?: typeof fetch;
  env?: Env;
  timeoutMs?: number;
}

/**
 * The default sink: inserts each row into `ai_usage` through PostgREST with
 * the project's secret key, so it bypasses RLS. Reads the environment on each
 * call, not at creation, and aborts the insert after `timeoutMs`.
 */
export function supabaseUsageSink(
  options: SupabaseSinkOptions = {},
): UsageSink {
  return async (row) => {
    const env = options.env ?? ((name: string) => Deno.env.get(name));
    const { url, headers } = backendAccess(env);

    const abort = new AbortController();
    const timer = setTimeout(
      () => abort.abort(),
      options.timeoutMs ?? USAGE_TIMEOUT_MS,
    );
    try {
      const res = await (options.fetch ?? fetch)(`${url}/rest/v1/ai_usage`, {
        method: "POST",
        headers: { ...headers, Prefer: "return=minimal" },
        body: JSON.stringify(row),
        signal: abort.signal,
      });
      if (!res.ok) {
        throw new Error(
          `ai_usage insert failed: HTTP ${res.status} ${await res.text()}`,
        );
      }
      await res.body?.cancel();
    } finally {
      clearTimeout(timer);
    }
  };
}
