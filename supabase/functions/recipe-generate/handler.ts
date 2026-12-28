// recipe-generate (#3): writes a recipe from the cook's request and saves it
// as the "Original" variant, version 1. Docs: docs/architecture.md#ai-functions.
import type { AiDeps } from "../_shared/ai/mod.ts";
import {
  requireServings,
  requireText,
} from "../_shared/ai/tasks/recipe-common.ts";
import { runRecipeGenerate } from "../_shared/ai/tasks/recipe-generate.ts";
import {
  chooseEaters,
  database,
  eatersReply,
  failure,
  loadHousehold,
  loadPantry,
  parseObject,
  parseOptions,
} from "../_shared/kitchen.ts";
import { authenticateUser, type UserDeps } from "../_shared/user.ts";

export interface RecipeGenerateDeps extends UserDeps {
  ai?: AiDeps;
  now?: () => Date;
}

const DEFAULT_SERVINGS = 4;

interface SavedIds {
  recipe_id: string;
  variant_id: string;
  version_id: string;
}

/**
 * POST with the signed-in user's token, which is checked against Supabase Auth
 * (`verify_jwt` is off in config.toml). The household, its members' diets and
 * allergies and its pantry are read here with that token (so Row Level
 * Security applies), and the app can't leave an allergy out.
 *
 * - `saved: true`: the recipe is saved; `uncheckedAllergies` may still need showing.
 * - `saved: false`: the recipe breaks someone's allergy. It is returned but
 *   not saved, so the app shows the allergy card and offers another try.
 *
 * Nothing is saved when an error comes back, so retrying is safe.
 */
export async function handleRecipeGenerate(
  req: Request,
  deps: RecipeGenerateDeps,
): Promise<Response> {
  if (req.method !== "POST") {
    return Response.json({ error: "method_not_allowed" }, { status: 405 });
  }
  try {
    const caller = await authenticateUser(req, deps);
    if (!caller) {
      return Response.json({ error: "unauthorized" }, { status: 401 });
    }
    const json = parseObject(await req.text());
    const options = parseOptions(json, deps.now);
    const request = requireText(json.request, "request");
    const servings = json.servings === undefined
      ? DEFAULT_SERVINGS
      : requireServings(json.servings);
    const db = database(caller, deps);

    const household = await loadHousehold(db, caller);
    if (!household) {
      return Response.json({ error: "no_household" }, { status: 403 });
    }
    const eaters = chooseEaters(household.members, options.eaters);
    const pantry = options.usePantry
      ? await loadPantry(db, household.id)
      : undefined;

    const result = await runRecipeGenerate({
      locale: options.locale,
      householdId: household.id,
      request,
      servings,
      eaters,
      pantry,
      today: options.today,
    }, deps.ai);

    const conflicts = result.allergyConflicts.length > 0;
    let saved: SavedIds | null = null;
    if (!conflicts) {
      const rows = await db.post<SavedIds[]>("rpc/create_recipe", {
        p_household_id: household.id,
        p_title: result.recipe.title,
        p_cover_colour: result.recipe.cover,
        p_content: result.recipe.content,
        p_change_note: changeNote(request),
      });
      saved = rows[0];
    }

    return Response.json({
      saved: saved !== null,
      recipe: {
        id: saved?.recipe_id ?? null,
        variantId: saved?.variant_id ?? null,
        versionId: saved?.version_id ?? null,
        variantName: "Original",
        version: 1,
        title: result.recipe.title,
        cover: result.recipe.cover,
        content: result.recipe.content,
      },
      eaters: eatersReply(eaters),
      allergyConflicts: result.allergyConflicts,
      uncheckedAllergies: result.uncheckedAllergies,
    });
  } catch (err) {
    return failure("recipe-generate", err);
  }
}

const NOTE_REQUEST_MAX = 280;

/** The history line for version 1. Cuts the request by code point, so an emoji is never split. */
function changeNote(request: string): string {
  const chars = [...request];
  const text = chars.length > NOTE_REQUEST_MAX
    ? `${chars.slice(0, NOTE_REQUEST_MAX).join("")}…`
    : request;
  return `Written from "${text}"`;
}
