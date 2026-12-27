import { assert, assertEquals, assertRejects } from "jsr:@std/assert@^1";
import { buildSite, SITE_FILES } from "./build.ts";

const CONFIG = {
  supabaseUrl: "https://ref.supabase.co/",
  publishableKey: "sb_publishable_abc123",
};
const legacyKey = (role: string) =>
  `eyJhbGciOiJIUzI1NiJ9.${
    btoa(JSON.stringify({ role })).replaceAll("=", "")
  }.x`;

Deno.test("build: the config has only the public values", async () => {
  const { files } = await buildSite(CONFIG);
  assertEquals([...files.keys()].sort(), [...SITE_FILES, "config.js"].sort());
  const text = files.get("config.js")!;
  assertEquals(
    JSON.parse(text.slice("export default ".length).replace(/;\s*$/, "")),
    {
      supabaseUrl: "https://ref.supabase.co",
      publishableKey: "sb_publishable_abc123",
      adminAiUrl: "https://ref.supabase.co/functions/v1/admin-ai",
    },
  );
});

Deno.test("build: a secret key or an http address stops it", async () => {
  const bad = [
    { ...CONFIG, publishableKey: "sb_secret_abc123" },
    { ...CONFIG, publishableKey: legacyKey("service_role") },
    { ...CONFIG, publishableKey: "" },
    { ...CONFIG, supabaseUrl: "http://ref.supabase.co" },
    { ...CONFIG, supabaseUrl: "" },
  ];
  for (const config of bad) await assertRejects(() => buildSite(config), Error);
  await buildSite({ ...CONFIG, publishableKey: legacyKey("anon") });
});

Deno.test("build: the policy allows our own files and Supabase, nothing else", async () => {
  const { files, headers } = await buildSite(CONFIG);
  const policy = headers["Content-Security-Policy"];
  assertEquals(policy.match(/https?:\/\/[^\s;]+/g), [
    "https://ref.supabase.co",
  ]);
  assert(policy.includes("default-src 'none'"));
  assert(policy.includes("frame-ancestors 'none'"));
  assertEquals(/unsafe|\*/.test(policy), false);
  assertEquals(headers["X-Robots-Tag"], "noindex, nofollow");
  const page = files.get("index.html")!;
  assert(page.includes("connect-src https://ref.supabase.co;"));
  assert(page.includes('name="robots" content="noindex'));
});

Deno.test("site: nothing from other addresses, no inline code, no HTML from text", async () => {
  const { files } = await buildSite(CONFIG);
  for (const name of SITE_FILES) {
    const text = files.get(name)!.replaceAll("https://ref.supabase.co", "");
    assertEquals(/https?:\/\//.test(text), false, `${name}: an address`);
    assertEquals(
      /innerHTML|outerHTML|insertAdjacentHTML|document\.write|eval\(|localStorage/
        .test(text),
      false,
      name,
    );
  }
  const page = files.get("index.html")!;
  assertEquals(
    /<script(?![^>]*\ssrc=)|<style|\sstyle=|\son\w+=/.test(page),
    false,
  );
});
