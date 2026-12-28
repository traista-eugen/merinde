// Changes a recipe in place, as a new version. See docs/architecture.md#recipe-edit-4.
// verify_jwt is off (config.toml): handleRecipeEdit checks the user's token itself.
import { handleRecipeEdit } from "./handler.ts";

Deno.serve((req) =>
  handleRecipeEdit(req, {
    supabaseUrl: Deno.env.get("SUPABASE_URL") ?? "",
    publicKey: Deno.env.get("SUPABASE_ANON_KEY"),
  })
);
