// Puts the static admin site together: the files in admin/site plus a config
// with the project's public values, and the headers its host must send.
//
//   ADMIN_SUPABASE_URL=https://<ref>.supabase.co \
//   ADMIN_PUBLISHABLE_KEY=sb_publishable_… \
//   npx deno run --allow-read=admin --allow-write=admin/dist --allow-env admin/build.ts
//
// Upload admin/dist to the host. `_headers` is read by Cloudflare Pages and
// Netlify; another host needs the same headers set its own way.

const SITE = new URL("./site/", import.meta.url);
const DIST = new URL("./dist/", import.meta.url);
export const SITE_FILES = [
  "index.html",
  "styles.css",
  "app.js",
  "api.js",
  "format.js",
  "session.js",
];

export interface SiteConfig {
  supabaseUrl: string;
  publishableKey: string;
  /** Defaults to the project's admin-ai function. */
  adminAiUrl?: string;
}

/** Everything here ends up in a public page, so only a key made for that gets through. */
function assertPublishable(key: string): void {
  if (/^sb_publishable_[\w-]+$/.test(key)) return;
  try {
    const payload = key.split(".")[1].replaceAll("-", "+").replaceAll("_", "/");
    if (JSON.parse(atob(payload)).role === "anon") return;
  } catch {
    // Not a legacy key either.
  }
  throw new Error(
    "ADMIN_PUBLISHABLE_KEY must be the project's publishable (or legacy anon) key, never a secret key",
  );
}

function assertUrl(value: string, name: string): URL {
  if (!URL.canParse(value)) throw new Error(`${name} must be a URL`);
  const url = new URL(value);
  const local = ["localhost", "127.0.0.1"].includes(url.hostname);
  if (url.protocol !== "https:" && !(local && url.protocol === "http:")) {
    throw new Error(`${name} must be https`);
  }
  return url;
}

function contentSecurityPolicy(origins: string[]): string {
  return [
    "default-src 'none'",
    "script-src 'self'",
    "style-src 'self'",
    // The authenticator QR code.
    "img-src data:",
    `connect-src ${[...new Set(origins)].join(" ")}`,
    "base-uri 'none'",
    "form-action 'none'",
  ].join("; ");
}

export async function buildSite(config: SiteConfig): Promise<{
  files: Map<string, string>;
  headers: Record<string, string>;
}> {
  assertPublishable(config.publishableKey);
  const supabase = assertUrl(config.supabaseUrl, "ADMIN_SUPABASE_URL").origin;
  const adminAi = assertUrl(
    config.adminAiUrl ?? `${supabase}/functions/v1/admin-ai`,
    "adminAiUrl",
  );
  const csp = contentSecurityPolicy([supabase, adminAi.origin]);
  const files = new Map<string, string>();
  for (const name of SITE_FILES) {
    const text = await Deno.readTextFile(new URL(name, SITE));
    files.set(
      name,
      name === "index.html" ? text.replace("__CSP__", csp) : text,
    );
  }
  const values = {
    supabaseUrl: supabase,
    publishableKey: config.publishableKey,
    adminAiUrl: adminAi.href,
  };
  files.set(
    "config.js",
    `export default ${JSON.stringify(values, null, 2)};\n`,
  );
  return {
    files,
    headers: {
      // frame-ancestors only works as a header, not in the page.
      "Content-Security-Policy": `${csp}; frame-ancestors 'none'`,
      "Strict-Transport-Security": "max-age=31536000",
      "X-Content-Type-Options": "nosniff",
      "X-Frame-Options": "DENY",
      "X-Robots-Tag": "noindex, nofollow",
      "Referrer-Policy": "no-referrer",
      "Permissions-Policy": "camera=(), microphone=(), geolocation=()",
      "Cache-Control": "no-cache",
    },
  };
}

if (import.meta.main) {
  const { files, headers } = await buildSite({
    supabaseUrl: Deno.env.get("ADMIN_SUPABASE_URL") ?? "",
    publishableKey: Deno.env.get("ADMIN_PUBLISHABLE_KEY") ?? "",
  });
  await Deno.mkdir(DIST, { recursive: true });
  for (const [name, text] of files) {
    await Deno.writeTextFile(new URL(name, DIST), text);
  }
  const lines = Object.entries(headers).map(([k, v]) => `  ${k}: ${v}\n`);
  await Deno.writeTextFile(new URL("_headers", DIST), `/*\n${lines.join("")}`);
  console.log(`admin/dist: ${files.size + 1} files`);
}
