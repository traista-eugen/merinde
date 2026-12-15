// What the receipt functions need from Supabase: who is calling, are they in the household, the
// database functions, and the receipt photos. Plain fetch against the REST APIs, like the AI usage
// sink, so there is no client library to bundle.
import { AiError, type ImageType } from "../ai/mod.ts";
import { type Env, secretKeys } from "../supabase-keys.ts";

const denoEnv: Env = (name) => Deno.env.get(name);

export const MAX_PHOTO_BYTES = 10 * 1024 * 1024;

export interface Backend {
  fetch: typeof fetch;
  url: string;
  /** Sent as `apikey` when checking a user's token. */
  anonKey: string;
  /** Bypasses RLS: the database functions and Storage reads. */
  secretKey: string;
}

/** The backend from the function's environment; throws `config` when a variable is missing. */
export function backendFromEnv(
  options: { env?: Env; fetch?: typeof fetch } = {},
): Backend {
  const env = options.env ?? denoEnv;
  const url = env("SUPABASE_URL")?.replace(/\/+$/, "");
  const anonKey = env("SUPABASE_ANON_KEY");
  const [secretKey] = secretKeys(env);
  if (!url || !anonKey || !secretKey) {
    throw new AiError(
      "config",
      "SUPABASE_URL, SUPABASE_ANON_KEY or a secret key is missing",
    );
  }
  return { fetch: options.fetch ?? fetch, url, anonKey, secretKey };
}

function serviceHeaders(b: Backend): Record<string, string> {
  const headers: Record<string, string> = { apikey: b.secretKey };
  // New sb_secret_ keys go only on apikey; the legacy key is a JWT and is also the bearer token.
  if (!b.secretKey.startsWith("sb_")) {
    headers.Authorization = `Bearer ${b.secretKey}`;
  }
  return headers;
}

/** The signed-in user's id for this request, or null: asks the auth server, so a forged token fails. */
export async function callerId(
  req: Request,
  b: Backend,
): Promise<string | null> {
  const bearer = /^Bearer\s+(\S+)$/i.exec(
    req.headers.get("authorization") ?? "",
  );
  if (!bearer) return null;
  const res = await b.fetch(`${b.url}/auth/v1/user`, {
    headers: { apikey: b.anonKey, Authorization: `Bearer ${bearer[1]}` },
  });
  if (!res.ok) {
    await res.body?.cancel();
    return null;
  }
  const user = await res.json();
  return typeof user?.id === "string" && user.id ? user.id : null;
}

export async function isMember(
  b: Backend,
  userId: string,
  householdId: string,
): Promise<boolean> {
  const query = new URLSearchParams({
    select: "user_id",
    household_id: `eq.${householdId}`,
    user_id: `eq.${userId}`,
  });
  const res = await b.fetch(`${b.url}/rest/v1/member?${query}`, {
    headers: serviceHeaders(b),
  });
  if (!res.ok) {
    throw new AiError(
      "upstream",
      `member lookup failed: HTTP ${res.status}`,
      await res.text(),
    );
  }
  const rows = await res.json();
  return Array.isArray(rows) && rows.length > 0;
}

export class RpcError extends Error {
  constructor(readonly code: string, message: string) {
    super(message);
    this.name = "RpcError";
  }
}

/** Calls a database function as the backend. A failure carries the Postgres error code. */
export async function rpc<T>(
  b: Backend,
  name: string,
  args: Record<string, unknown>,
): Promise<T> {
  const res = await b.fetch(`${b.url}/rest/v1/rpc/${name}`, {
    method: "POST",
    headers: { ...serviceHeaders(b), "Content-Type": "application/json" },
    body: JSON.stringify(args),
  });
  if (!res.ok) {
    let code = String(res.status);
    let message = `HTTP ${res.status}`;
    try {
      const body = await res.json();
      if (typeof body?.code === "string") code = body.code;
      if (typeof body?.message === "string") message = body.message;
    } catch {
      // Not JSON: keep the status.
    }
    throw new RpcError(code, message);
  }
  return await res.json() as T;
}

/** A receipt photo from the private bucket, read with the secret key. */
export async function downloadPhoto(
  b: Backend,
  path: string,
): Promise<{ base64: string; mimeType: ImageType }> {
  const encoded = path.split("/").map(encodeURIComponent).join("/");
  const res = await b.fetch(`${b.url}/storage/v1/object/receipts/${encoded}`, {
    headers: serviceHeaders(b),
  });
  if (res.status === 404 || res.status === 400) {
    await res.body?.cancel();
    throw new AiError("bad_request", `There is no photo at ${path}`);
  }
  if (!res.ok) {
    throw new AiError(
      "upstream",
      `photo download failed: HTTP ${res.status}`,
      await res.text(),
    );
  }
  const bytes = new Uint8Array(await res.arrayBuffer());
  if (bytes.length > MAX_PHOTO_BYTES) {
    throw new AiError("bad_request", "A photo can be at most 10 MB");
  }
  const mimeType = sniffImage(bytes);
  if (!mimeType) {
    throw new AiError("bad_request", "Photos must be JPEG, PNG or WebP");
  }
  return { base64: toBase64(bytes), mimeType };
}

/** The type from the file's first bytes: the AI refuses anything else, such as HEIC. */
export function sniffImage(bytes: Uint8Array): ImageType | null {
  const at = (offset: number, ...values: number[]) =>
    values.every((v, i) => bytes[offset + i] === v);
  if (at(0, 0xff, 0xd8, 0xff)) return "image/jpeg";
  if (at(0, 0x89, 0x50, 0x4e, 0x47)) return "image/png";
  if (at(0, 0x52, 0x49, 0x46, 0x46) && at(8, 0x57, 0x45, 0x42, 0x50)) {
    return "image/webp";
  }
  return null;
}

function toBase64(bytes: Uint8Array): string {
  let binary = "";
  const chunk = 0x8000;
  for (let i = 0; i < bytes.length; i += chunk) {
    binary += String.fromCharCode(...bytes.subarray(i, i + chunk));
  }
  return btoa(binary);
}

/** Maps a failed database function to an answer for the app; unknown codes become a 500. */
export function rpcErrorResponse(err: unknown): Response | null {
  if (!(err instanceof RpcError)) return null;
  switch (err.code) {
    case "42501":
      return Response.json({ error: "forbidden" }, { status: 403 });
    case "23505":
      return Response.json({ error: "already_saved" }, { status: 409 });
    case "22023": // the function's own message, written for the app
      return Response.json({ error: "bad_request", message: err.message }, {
        status: 400,
      });
    case "22003": // a number too large for its column
    case "22P02": // an invalid UUID, date or number
    case "23503": // a product that doesn't exist
    case "23514": // a check constraint
      console.error(`[receipt] rejected: ${err.code} ${err.message}`);
      return Response.json({ error: "bad_request" }, { status: 400 });
    default:
      console.error(`[receipt] database error: ${err.code} ${err.message}`);
      return Response.json({ error: "internal" }, { status: 500 });
  }
}
