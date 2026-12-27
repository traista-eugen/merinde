// The AI settings behind the admin website. See docs/architecture.md#web-admin.
// verify_jwt is off (config.toml): handleAdminAi checks the token, the second
// step and the admin role itself.
import { handleAdminAi } from "./handler.ts";

Deno.serve((req) =>
  handleAdminAi(req, {
    supabaseUrl: Deno.env.get("SUPABASE_URL") ?? "",
    publicKey: Deno.env.get("SUPABASE_ANON_KEY"),
    adminOrigin: Deno.env.get("ADMIN_ORIGIN"),
  })
);
