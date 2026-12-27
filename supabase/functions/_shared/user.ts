// Edge functions the app calls as a signed-in user. They run with
// verify_jwt = false and check the user here, so the check works with the
// project's current JWT signing keys, and so the same token can be sent on to
// the database: row-level security then applies to the user, not to us.

const REQUEST_TIMEOUT_MS = 10_000;
const UUID = /^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$/i;

export interface UserDeps {
  /** The project URL, e.g. https://abc.supabase.co. */
  supabaseUrl: string;
  /** Used when the request has no `apikey` header: the publishable (anon) key. */
  publicKey?: string;
  fetch?: typeof fetch;
}

/** A verified caller and the headers to call Supabase's APIs as them. */
export interface Caller {
  userId: string;
  headers: Record<string, string>;
}

export function isUuid(value: unknown): value is string {
  return typeof value === "string" && UUID.test(value);
}

/** The caller, or null when the request has no valid user token. */
export async function authenticateUser(
  req: Request,
  deps: UserDeps,
): Promise<Caller | null> {
  const token = /^Bearer\s+(\S+)$/i.exec(
    req.headers.get("authorization") ?? "",
  )?.[1];
  const apikey = req.headers.get("apikey") ?? deps.publicKey;
  if (!token || !apikey) return null;

  const headers: Record<string, string> = {
    apikey,
    Authorization: `Bearer ${token}`,
  };
  const res = await (deps.fetch ?? fetch)(
    `${baseUrl(deps)}/auth/v1/user`,
    { headers, signal: AbortSignal.timeout(REQUEST_TIMEOUT_MS) },
  );
  if (!res.ok) {
    await res.body?.cancel();
    return null;
  }
  const user = await res.json().catch(() => null);
  // A secret key has no user behind it, so it is not a caller either.
  return isUuid(user?.id) ? { userId: user.id, headers } : null;
}

/**
 * True when the session behind the caller's token passed the second sign-in
 * step. Only for a caller from authenticateUser(): Auth checked that token's
 * signature, so its claims can be read as they are.
 */
export function passedSecondStep(caller: Caller): boolean {
  try {
    const payload = caller.headers.Authorization.split(".")[1]
      .replaceAll("-", "+").replaceAll("_", "/");
    const claims = JSON.parse(atob(payload));
    return claims.sub === caller.userId && claims.aal === "aal2";
  } catch {
    return false;
  }
}

/** True when the user is a member of the household. Asked as the user, so RLS decides. */
export async function isHouseholdMember(
  caller: Caller,
  householdId: string,
  deps: UserDeps,
): Promise<boolean> {
  if (!isUuid(householdId)) return false;
  const query = `select=household_id&household_id=eq.${householdId}` +
    `&user_id=eq.${caller.userId}&limit=1`;
  const res = await (deps.fetch ?? fetch)(
    `${baseUrl(deps)}/rest/v1/member?${query}`,
    {
      headers: caller.headers,
      signal: AbortSignal.timeout(REQUEST_TIMEOUT_MS),
    },
  );
  if (!res.ok) {
    throw new Error(
      `member lookup failed: HTTP ${res.status} ${await res.text()}`,
    );
  }
  const rows = await res.json();
  return Array.isArray(rows) && rows.length > 0;
}

/** Calls a database function through PostgREST as the user. */
export async function callRpc<T>(
  caller: Caller,
  name: string,
  args: unknown,
  deps: UserDeps,
): Promise<T> {
  const res = await (deps.fetch ?? fetch)(
    `${baseUrl(deps)}/rest/v1/rpc/${name}`,
    {
      method: "POST",
      headers: { ...caller.headers, "Content-Type": "application/json" },
      body: JSON.stringify(args),
      signal: AbortSignal.timeout(REQUEST_TIMEOUT_MS),
    },
  );
  if (!res.ok) {
    throw new Error(`${name} failed: HTTP ${res.status} ${await res.text()}`);
  }
  return await res.json() as T;
}

function baseUrl(deps: UserDeps): string {
  return deps.supabaseUrl.replace(/\/+$/, "");
}
