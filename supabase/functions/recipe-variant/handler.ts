// recipe-variant (#5): makes a named variant from the one the cook is on and
// saves it next to it. Docs: docs/architecture.md#recipe-variant-5.
import type { AiDeps } from "../_shared/ai/mod.ts";
import { requireText } from "../_shared/ai/tasks/recipe-common.ts";
import { runRecipeVariant } from "../_shared/ai/tasks/recipe-variant.ts";
import {
  chooseEaters,
  database,
  eatersReply,
  failure,
  loadHousehold,
  loadPantry,
  loadVariant,
  parseObject,
  parseOptions,
  parseSource,
} from "../_shared/kitchen.ts";
import { authenticateUser, type UserDeps } from "../_shared/user.ts";

export interface RecipeVariantDeps extends UserDeps {
  ai?: AiDeps;
  now?: () => Date;
}

interface VariantRow {
  variant_id: string;
  variant_name: string;
  version_id: string;
  saved_at: string;
}

/**
 * POST with the signed-in user's token. As in recipe-edit, the recipe, the
 * allergies and the pantry are read here, and `409 changed` means the source
 * has a newer version than the one on screen. The source is never touched.
 *
 * - `saved: true`: `variant` is the new one, at version 1.
 * - `saved: false`: it would break someone's allergy, so nothing was saved.
 */
export async function handleRecipeVariant(
  req: Request,
  deps: RecipeVariantDeps,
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
    const source = parseSource(json);
    const request = requireText(json.request, "request");
    const options = parseOptions(json, deps.now);
    const db = database(caller, deps);

    const household = await loadHousehold(db, caller);
    if (!household) {
      return Response.json({ error: "no_household" }, { status: 403 });
    }
    const eaters = chooseEaters(household.members, options.eaters);
    const recipe = await loadVariant(db, household.id, source.variantId);
    if (!recipe) return Response.json({ error: "not_found" }, { status: 404 });
    if (recipe.version !== source.version) {
      return Response.json({ error: "changed" }, { status: 409 });
    }
    const pantry = options.usePantry
      ? await loadPantry(db, household.id)
      : undefined;

    const result = await runRecipeVariant({
      locale: options.locale,
      householdId: household.id,
      recipe,
      request,
      eaters,
      pantry,
      today: options.today,
    }, deps.ai);

    const check = {
      eaters: eatersReply(eaters),
      allergyConflicts: result.allergyConflicts,
      uncheckedAllergies: result.uncheckedAllergies,
    };
    if (result.allergyConflicts.length > 0) {
      return Response.json({ saved: false, variant: null, ...check });
    }

    const [row] = await db.post<VariantRow[]>("rpc/create_recipe_variant", {
      p_household_id: household.id,
      p_recipe_id: recipe.recipeId,
      p_name: result.variantName,
      p_content: result.content,
      p_change_note: result.changeNote,
    });
    return Response.json({
      saved: true,
      variant: {
        id: row.variant_id,
        // Numbered when the recipe already has a variant with this name.
        name: row.variant_name,
        version: {
          id: row.version_id,
          number: 1,
          content: result.content,
          changeNote: result.changeNote,
          createdBy: caller.userId,
          createdAt: row.saved_at,
        },
      },
      ...check,
    });
  } catch (err) {
    return failure("recipe-variant", err);
  }
}
