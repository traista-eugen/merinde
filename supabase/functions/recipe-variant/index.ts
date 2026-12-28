// Adds a variant to a recipe. See docs/architecture.md#recipe-variant-5.
// verify_jwt is off (config.toml): handleRecipeVariant checks the user's token itself.
import { handleRecipeVariant } from "./handler.ts";

Deno.serve((req) =>
  handleRecipeVariant(req, {
    supabaseUrl: Deno.env.get("SUPABASE_URL") ?? "",
    publicKey: Deno.env.get("SUPABASE_ANON_KEY"),
  })
);
