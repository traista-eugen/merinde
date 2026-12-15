// Turns a typed or dictated list into pantry items. See docs/architecture.md#ai-functions.
// verify_jwt is off (config.toml): handlePantryParse checks the user's token itself.
import { handlePantryParse } from "./handler.ts";

Deno.serve((req) =>
  handlePantryParse(req, {
    supabaseUrl: Deno.env.get("SUPABASE_URL") ?? "",
    publicKey: Deno.env.get("SUPABASE_ANON_KEY"),
  })
);
