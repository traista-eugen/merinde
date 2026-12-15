// The app calls this with the signed-in user's token, so the platform's JWT
// check stays on (the default); the handler then reads and writes as that user.
import { handleRecipeGenerate } from "./handler.ts";

Deno.serve((req) =>
  handleRecipeGenerate(req, {
    supabaseUrl: Deno.env.get("SUPABASE_URL") ?? "",
    anonKey: Deno.env.get("SUPABASE_ANON_KEY"),
  })
);
