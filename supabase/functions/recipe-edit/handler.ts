// recipe-edit (#4): applies the cook's change to a variant and saves it as that
// variant's next version. Docs: docs/architecture.md#recipe-edit-4.
import { normalize } from "../_shared/allergy.ts";
import type { AiDeps } from "../_shared/ai/mod.ts";
import {
  type RecipeContent,
  requireText,
} from "../_shared/ai/tasks/recipe-common.ts";
import { runRecipeEdit } from "../_shared/ai/tasks/recipe-edit.ts";
import {
  chooseEaters,
  database,
  DatabaseError,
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

export interface RecipeEditDeps extends UserDeps {
  ai?: AiDeps;
  now?: () => Date;
}

interface VersionRow {
  id: string;
  version: number;
  created_at: string;
}

/**
 * POST with the signed-in user's token. The recipe, the members' allergies and
 * the pantry are read here with that token, never taken from the app.
 *
 * - `saved: true`: `version` is the variant's new version; `changes` says what
 *   to highlight.
 * - `saved: false`: the change would break someone's allergy, so nothing was
 *   saved; `allergyConflicts` says why.
 * - `409 changed`: someone else saved a version since the one on screen. The
 *   change isn't applied to a recipe the cook hasn't seen.
 */
export async function handleRecipeEdit(
  req: Request,
  deps: RecipeEditDeps,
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
    const change = requireText(json.change, "change");
    const options = parseOptions(json, deps.now);
    const db = database(caller, deps);

    const household = await loadHousehold(db, caller);
    if (!household) {
      return Response.json({ error: "no_household" }, { status: 403 });
    }
    const eaters = chooseEaters(household.members, options.eaters);
    const recipe = await loadVariant(db, household.id, source.variantId);
    if (!recipe) return Response.json({ error: "not_found" }, { status: 404 });
    if (recipe.version !== source.version) return changed();
    const pantry = options.usePantry
      ? await loadPantry(db, household.id)
      : undefined;

    const result = await runRecipeEdit({
      locale: options.locale,
      householdId: household.id,
      recipe,
      change,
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
      return Response.json({ saved: false, version: null, ...check });
    }

    let row: VersionRow;
    try {
      // The number is unique per variant, so of two edits of the same version
      // only the first is saved.
      [row] = await db.post<VersionRow[]>(
        "recipe_version?select=id,version,created_at",
        {
          household_id: household.id,
          recipe_variant_id: recipe.variantId,
          version: recipe.version + 1,
          content: result.content,
          change_note: result.changeNote,
        },
      );
    } catch (err) {
      if (err instanceof DatabaseError && err.status === 409) return changed();
      throw err;
    }

    return Response.json({
      saved: true,
      version: {
        id: row.id,
        number: row.version,
        content: result.content,
        changeNote: result.changeNote,
        createdBy: caller.userId,
        createdAt: row.created_at,
      },
      changes: changesBetween(recipe.content, result.content),
      ...check,
    });
  } catch (err) {
    return failure("recipe-edit", err);
  }
}

function changed(): Response {
  return Response.json({ error: "changed" }, { status: 409 });
}

/** Positions, in the new content, of the ingredients and steps that are new or different. */
export function changesBetween(
  before: RecipeContent,
  after: RecipeContent,
): { ingredients: number[]; steps: number[] } {
  const line = (i: RecipeContent["ingredients"][number]) =>
    [normalize(i.name), i.quantity, i.unit].join("|");
  return {
    ingredients: notIn(
      before.ingredients.map(line),
      after.ingredients.map(line),
    ),
    // A step that only moved, because one before it went away, isn't a change.
    steps: notIn(before.steps.map(normalize), after.steps.map(normalize)),
  };
}

function notIn(before: string[], after: string[]): number[] {
  const left = [...before];
  return after.flatMap((text, index) => {
    const found = left.indexOf(text);
    if (found < 0) return [index];
    left.splice(found, 1);
    return [];
  });
}
