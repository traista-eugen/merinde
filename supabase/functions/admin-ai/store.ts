// The admin's settings in the database. Every function there checks again that
// the actor is an admin (migration 20261227120000_ai_admin.sql).
import type { Provider, TaskGroup } from "../_shared/ai/mod.ts";
import { backendAccess, type Env } from "../_shared/supabase-keys.ts";

const TIMEOUT_MS = 10_000;

export interface KeyTest {
  ok: boolean;
  at: string;
  ms: number;
  model: string;
  /** Why it failed; see KeyProblem in checks.ts. */
  error: string | null;
}

export interface SampleTest {
  at: string;
  model: string;
  results: { name: string; ok: boolean; ms: number; note: string | null }[];
}

export interface StoredState {
  /** Providers in use, the primary first. */
  order: Provider[];
  providers: Record<Provider, {
    model: string | null;
    key_last4: string | null;
    key_saved_at: string | null;
    key_saved_by: string | null;
    key_test: KeyTest | null;
    sample_test: SampleTest | null;
  }>;
  tasks: Partial<Record<TaskGroup, Provider>>;
  month_start: string;
  usage: {
    provider: Provider;
    model: string;
    calls: number;
    failed: number;
    total_ms: number;
    timed_calls: number;
    prompt_tokens: number;
    completion_tokens: number;
  }[];
  history: {
    id: number;
    at: string;
    admin: string | null;
    action: string;
    subject: string;
    from_value: string | null;
    to_value: string | null;
  }[];
}

/** A change the database refused. */
export class StoreError extends Error {
  constructor(
    readonly kind: "conflict" | "refused" | "not_admin",
    message: string,
  ) {
    super(message);
  }
}

export interface Store {
  isAdmin(): Promise<boolean>;
  state(): Promise<StoredState>;
  key(provider: Provider): Promise<string | null>;
  setOrder(expected: Provider[], order: Provider[]): Promise<void>;
  setModel(provider: Provider, model: string): Promise<void>;
  setTaskProvider(task: TaskGroup, provider: Provider | null): Promise<void>;
  /** `turnOn`: also put it last in the order, unless it's already there. */
  saveKey(
    provider: Provider,
    key: string,
    test: KeyTest,
    turnOn: boolean,
  ): Promise<void>;
  removeKey(provider: Provider): Promise<void>;
  saveTest(
    provider: Provider,
    keyTest: KeyTest | null,
    sampleTest: SampleTest | null,
  ): Promise<void>;
}

export function adminStore(
  actor: string,
  deps: { fetch?: typeof fetch; env?: Env } = {},
): Store {
  async function rpc<T>(name: string, args: object): Promise<T> {
    const { url, headers } = backendAccess(deps.env);
    const res = await (deps.fetch ?? fetch)(`${url}/rest/v1/rpc/${name}`, {
      method: "POST",
      headers,
      body: JSON.stringify({ actor, ...args }),
      signal: AbortSignal.timeout(TIMEOUT_MS),
    });
    if (!res.ok) {
      const error = await res.json().catch(() => null);
      const message = String(error?.message ?? "");
      if (error?.code === "PT409") throw new StoreError("conflict", message);
      if (error?.code === "42501") throw new StoreError("not_admin", message);
      if (error?.code === "22023") throw new StoreError("refused", message);
      // Only the code: a database message can repeat what we sent.
      throw new Error(`${name} failed: HTTP ${res.status} ${error?.code}`);
    }
    // Functions that return nothing answer 204.
    const text = await res.text();
    return (text ? JSON.parse(text) : null) as T;
  }
  return {
    isAdmin: () => rpc("is_app_admin", {}),
    state: () => rpc("ai_admin_state", {}),
    key: (provider) => rpc("ai_provider_key", { provider_name: provider }),
    setOrder: (expected, order) =>
      rpc("ai_set_order", { expected, new_order: order }),
    setModel: (provider, model) =>
      rpc("ai_set_model", { provider_name: provider, new_model: model }),
    setTaskProvider: (task, provider) =>
      rpc("ai_set_task_provider", { task_name: task, provider_name: provider }),
    saveKey: (provider, key, test, turnOn) =>
      rpc("ai_save_key", {
        provider_name: provider,
        new_key: key,
        test,
        turn_on: turnOn,
      }),
    removeKey: (provider) => rpc("ai_remove_key", { provider_name: provider }),
    saveTest: (provider, keyTest, sampleTest) =>
      rpc("ai_save_test", {
        provider_name: provider,
        new_key_test: keyTest,
        new_sample_test: sampleTest,
      }),
  };
}
