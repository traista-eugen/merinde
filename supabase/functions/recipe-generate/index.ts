// Writes a recipe from the cook's request. See docs/architecture.md#recipe-generate-3.
// verify_jwt is off (config.toml): handleRecipeGenerate checks the user's token itself.
import { handleRecipeGenerate } from "./handler.ts";

Deno.serve((req) =>
  handleRecipeGenerate(req, {
    supabaseUrl: Deno.env.get("SUPABASE_URL") ?? "",
    publicKey: Deno.env.get("SUPABASE_ANON_KEY"),
  })
);
