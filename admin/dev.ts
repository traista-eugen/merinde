// The admin site on http://localhost:8788, against the local Supabase stack
// (`npx supabase start`), with the same headers as in production. It also makes
// a local admin account, LOCAL_ADMIN below; the first sign-in sets up its code.
//
//   npx deno run -A admin/dev.ts            uses `npx supabase functions serve`
//   npx deno run -A admin/dev.ts --fake-ai  runs admin-ai here with made-up providers: any key
//                                           works, unless it has "refused", "noaccess" or "nocredit"
//                                           in it. Meta starts with a refused backend secret
import type { JsonSchema } from "../supabase/functions/_shared/ai/schema.ts";
import { handleAdminAi } from "../supabase/functions/admin-ai/handler.ts";
import { buildSite } from "./build.ts";

const PORT = 8788;
const FUNCTION_PORT = 8789;
const ORIGIN = `http://localhost:${PORT}`;
const TYPES: Record<string, string> = {
  html: "text/html; charset=utf-8",
  css: "text/css; charset=utf-8",
  js: "text/javascript; charset=utf-8",
};
/** Exists only in the local stack. */
const LOCAL_ADMIN = {
  email: "admin@example.test",
  password: "local-admin-only",
};
const fake = Deno.args.includes("--fake-ai");

const status = await new Deno.Command("npx", {
  args: ["--yes", "supabase", "status", "-o", "json"],
  stderr: "null",
}).output();
if (!status.success) {
  console.error("The local Supabase stack isn't running: npx supabase start");
  Deno.exit(1);
}
const local = JSON.parse(new TextDecoder().decode(status.stdout));
const publishableKey: string = local.PUBLISHABLE_KEY ?? local.ANON_KEY;
const secretKey: string = local.SECRET_KEY ?? local.SERVICE_ROLE_KEY;
await createLocalAdmin();

const { files, headers } = await buildSite({
  supabaseUrl: local.API_URL,
  publishableKey,
  adminAiUrl: fake ? `http://localhost:${FUNCTION_PORT}/admin-ai` : undefined,
});

Deno.serve({ port: PORT, hostname: "localhost" }, (req) => {
  const path = new URL(req.url).pathname.slice(1) || "index.html";
  const text = files.get(path);
  return text === undefined
    ? new Response("Not found", { status: 404, headers })
    : new Response(text, {
      headers: { ...headers, "Content-Type": TYPES[path.split(".").pop()!] },
    });
});

if (fake) {
  const env: Record<string, string> = {
    SUPABASE_URL: local.API_URL,
    SUPABASE_SERVICE_ROLE_KEY: secretKey,
    META_API_KEY: "made-up-refused-secret",
  };
  Deno.serve(
    { port: FUNCTION_PORT, hostname: "localhost" },
    (req) =>
      handleAdminAi(req, {
        supabaseUrl: local.API_URL,
        publicKey: publishableKey,
        adminOrigin: ORIGIN,
        env: (name) => env[name],
        // Not logged to ai_usage: these calls cost nothing.
        ai: { fetch: fakeProviders, usageSink: () => Promise.resolve() },
      }),
  );
}

async function createLocalAdmin(): Promise<void> {
  if (!["127.0.0.1", "localhost"].includes(new URL(local.API_URL).hostname)) {
    throw new Error("not a local stack");
  }
  const res = await fetch(`${local.API_URL}/auth/v1/admin/users`, {
    method: "POST",
    headers: { apikey: secretKey, "Content-Type": "application/json" },
    body: JSON.stringify({ ...LOCAL_ADMIN, email_confirm: true }),
  });
  // 422: it's there from last time.
  if (!res.ok && res.status !== 422) {
    throw new Error(`Couldn't make the local admin: ${await res.text()}`);
  }
  await res.body?.cancel();
  // Straight in the database, like in the dashboard: no API key can add an admin.
  const { success } = await new Deno.Command("docker", {
    args: [
      "exec",
      "supabase_db_merinde",
      "psql",
      "-U",
      "postgres",
      "-qc",
      `insert into public.app_admin (user_id) select id from auth.users
       where email = '${LOCAL_ADMIN.email}' on conflict do nothing`,
    ],
  }).output();
  if (!success) throw new Error("Couldn't add the local admin to app_admin");
}

/** Answers like a provider would, with the smallest value that fits the schema. */
async function fakeProviders(
  _input: string | URL | Request,
  init: RequestInit = {},
): Promise<Response> {
  await new Promise((resolve) => setTimeout(resolve, 400));
  const headers = new Headers(init.headers);
  const key = headers.get("x-api-key") ?? headers.get("authorization") ?? "";
  if (key.includes("refused")) return new Response("", { status: 401 });
  if (key.includes("noaccess")) return new Response("", { status: 403 });
  if (key.includes("nocredit")) return new Response("", { status: 402 });
  const body = JSON.parse(String(init.body));
  const schema = body.output_config?.format.schema ??
    body.response_format.json_schema.schema;
  const text = JSON.stringify(smallest(schema));
  return headers.has("x-api-key")
    ? Response.json({
      content: [{ type: "text", text }],
      stop_reason: "end_turn",
      usage: { input_tokens: 50, output_tokens: 10 },
    })
    : Response.json({
      choices: [{ message: { content: text }, finish_reason: "stop" }],
      usage: { prompt_tokens: 50, completion_tokens: 10 },
    });
}

function smallest(schema: JsonSchema): unknown {
  if (schema.const !== undefined) return schema.const;
  if (schema.enum) return schema.enum[0];
  if (schema.anyOf) return smallest(schema.anyOf[0]);
  switch (Array.isArray(schema.type) ? schema.type[0] : schema.type) {
    case "object":
      return Object.fromEntries(
        Object.entries(schema.properties ?? {}).map((
          [name, child],
        ) => [name, smallest(child)]),
      );
    case "array":
      return Array.from(
        { length: schema.minItems ?? 0 },
        () => smallest(schema.items!),
      );
    case "string":
      return schema.format === "date"
        ? new Date().toISOString().slice(0, 10)
        : "x".repeat(Math.max(1, schema.minLength ?? 1));
    case "integer":
    case "number":
      return Math.max(1, schema.minimum ?? 1);
    case "boolean":
      return true;
    default:
      return null;
  }
}

console.log(`Merinde admin: ${ORIGIN}${fake ? " (made-up AI providers)" : ""}`);
