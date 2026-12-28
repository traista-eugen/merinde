// Plans meals for the household. See docs/architecture.md#meal-plan-11.
// verify_jwt is off (config.toml): handleMealPlan checks the user's token itself.
import { handleMealPlan } from "./handler.ts";

Deno.serve((req) =>
  handleMealPlan(req, {
    supabaseUrl: Deno.env.get("SUPABASE_URL") ?? "",
    publicKey: Deno.env.get("SUPABASE_ANON_KEY"),
  })
);
