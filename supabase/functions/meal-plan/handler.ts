// meal-plan (#11): plans the asked meals, with saved or new recipes, and
// leaves every other meal alone. Docs: docs/architecture.md#meal-plan-11.
import { type AiDeps, AiError } from "../_shared/ai/mod.ts";
import {
  type FixedMeal,
  type Meal,
  MEALS,
  type PlanDay,
  type PlannedMeal,
  runMealPlan,
  type SavedRecipe,
} from "../_shared/ai/tasks/meal-plan.ts";
import {
  optionalText,
  type RecipeContent,
  requireDate,
} from "../_shared/ai/tasks/recipe-common.ts";
import {
  type Eater,
  findAllergyConflicts,
  findUncheckedAllergies,
} from "../_shared/allergy.ts";
import {
  chooseEaters,
  type Database,
  database,
  eatersReply,
  failure,
  loadHousehold,
  loadPantry,
  parseObject,
  parseOptions,
} from "../_shared/kitchen.ts";
import { authenticateUser, isUuid, type UserDeps } from "../_shared/user.ts";

const SAVED_RECIPES_LIMIT = 100;
const PLAN_LIMIT = 60;

export interface MealPlanDeps extends UserDeps {
  ai?: AiDeps;
  now?: () => Date;
}

/** A meal to plan, and the entry the cook sees there now. */
interface Slot {
  date: string;
  meal: Meal;
  replaces: string | null;
}

interface PlanRow {
  id: string;
  planned_on: string;
  meal: Meal;
  cooked_at: string | null;
  recipe_variant: {
    id: string;
    recipe: { title: string };
    recipe_version: { content: RecipeContent }[];
  } | null;
}

interface SavedRow {
  planned_on: string;
  meal: Meal;
  planned: boolean;
  entry_id: string | null;
  variant_id: string | null;
}

/**
 * POST with the signed-in user's token. The app says which meals to plan and
 * which entry it shows for each; allergies, the pantry, the saved recipes and
 * the rest of the plan are read here.
 *
 * - `planned`: saved, each with its recipe variant.
 * - `kept`: another member changed these meanwhile, so theirs stay.
 * - `blocked`: these would break someone's allergy, so they aren't saved.
 */
export async function handleMealPlan(
  req: Request,
  deps: MealPlanDeps,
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
    const asked = parseSlots(json.meals);
    const request = optionalText(json.request, "request");
    const preferFavourites = json.preferFavourites ?? false;
    if (typeof preferFavourites !== "boolean") {
      throw new AiError(
        "bad_request",
        "preferFavourites must be true or false",
      );
    }
    const options = parseOptions(json, deps.now);
    const db = database(caller, deps);

    const household = await loadHousehold(db, caller);
    if (!household) {
      return Response.json({ error: "no_household" }, { status: 403 });
    }
    const eaters = chooseEaters(household.members, options.eaters);

    const plan = await loadPlan(db, household.id, asked, options.today);
    const entryAt = (slot: { date: string; meal: string }) =>
      plan.find((e) => e.planned_on === slot.date && e.meal === slot.meal);
    // Someone changed these before the plan even starts, so don't pay for them.
    const stale = asked.filter((s) => (entryAt(s)?.id ?? null) !== s.replaces);
    const slots = asked.filter((s) => !stale.includes(s));
    const check = {
      eaters: eatersReply(eaters),
      uncheckedAllergies: findUncheckedAllergies(eaters),
    };
    if (slots.length === 0) {
      return Response.json({
        planned: [],
        kept: stale.map(place),
        blocked: [],
        ...check,
      });
    }

    const replaced = slots.flatMap((s) => entryAt(s) ?? []);
    const fixed = plan.filter((e) => !replaced.includes(e));
    const pantry = options.usePantry ? await loadPantry(db, household.id) : [];
    const used = new Set(plan.flatMap((e) => e.recipe_variant?.id ?? []));
    const savedRecipes = (await loadSavedRecipes(db, household.id, eaters))
      .filter((r) => !used.has(r.variantId));

    const result = await runMealPlan({
      locale: options.locale,
      householdId: household.id,
      days: days(slots),
      servings: eaters.length,
      eaters,
      pantry,
      savedRecipes,
      preferFavourites,
      planned: fixed.flatMap(asFixedMeal),
      avoid: replaced.flatMap((e) => e.recipe_variant?.recipe.title ?? []),
      request,
      today: options.today,
    }, deps.ai);

    const conflictsOf = (m: PlannedMeal) =>
      result.allergyConflicts.filter((c) => c.where === `${m.date} ${m.meal}`);
    const safe = result.meals.filter((m) => conflictsOf(m).length === 0);
    const rows = safe.length === 0
      ? []
      : await db.post<SavedRow[]>("rpc/plan_meals", {
        p_household_id: household.id,
        meals: safe.map((m) => ({
          planned_on: m.date,
          meal: m.meal,
          servings: eaters.length,
          eaters: options.eaters ?? null,
          replaces: slots.find((s) => s.date === m.date && s.meal === m.meal)!
            .replaces,
          ...(m.saved ? { variant_id: m.saved.variantId } : {
            title: m.recipe!.title,
            cover_colour: m.recipe!.cover,
            content: m.recipe!.content,
          }),
        })),
      });

    return Response.json({
      planned: rows.filter((r) => r.planned).map((r) => ({
        date: r.planned_on,
        meal: r.meal,
        entryId: r.entry_id,
        variantId: r.variant_id,
      })),
      kept: [
        ...stale.map(place),
        ...rows.filter((r) => !r.planned).map((r) => ({
          date: r.planned_on,
          meal: r.meal,
        })),
      ],
      blocked: result.meals.filter((m) => conflictsOf(m).length > 0).map((
        m,
      ) => ({
        date: m.date,
        meal: m.meal,
        title: m.saved?.title ?? m.recipe!.title,
        allergyConflicts: conflictsOf(m),
      })),
      ...check,
    });
  } catch (err) {
    return failure("meal-plan", err);
  }
}

const place = ({ date, meal }: Slot) => ({ date, meal });

function parseSlots(value: unknown): Slot[] {
  if (!Array.isArray(value) || value.length < 1 || value.length > 28) {
    throw new AiError("bad_request", "meals must list 1 to 28 meals");
  }
  const seen = new Set<string>();
  return value.map((entry) => {
    const date = requireDate(entry?.date, "meals[].date");
    if (!(MEALS as readonly unknown[]).includes(entry.meal)) {
      throw new AiError(
        "bad_request",
        `meals[].meal must be one of ${MEALS.join(", ")}`,
      );
    }
    if (entry.replaces !== null && !isUuid(entry.replaces)) {
      throw new AiError(
        "bad_request",
        "meals[].replaces must be the id of the entry shown there, or null",
      );
    }
    const key = `${date} ${entry.meal}`;
    if (seen.has(key)) {
      throw new AiError("bad_request", `${key} is listed twice`);
    }
    seen.add(key);
    return {
      date,
      meal: entry.meal,
      replaces: entry.replaces?.toLowerCase() ?? null,
    };
  });
}

/** By date, and the meals of a day in the order they are eaten. */
function days(slots: Slot[]): PlanDay[] {
  return [...new Set(slots.map((s) => s.date))].toSorted().map((date) => ({
    date,
    meals: MEALS.filter((meal) =>
      slots.some((s) => s.date === date && s.meal === meal)
    ),
  }));
}

/** The plan from today to a week after the last asked day. */
function loadPlan(
  db: Database,
  householdId: string,
  slots: Slot[],
  today: string,
): Promise<PlanRow[]> {
  const dates = [today, ...slots.map((s) => s.date)].toSorted();
  return db.get<PlanRow[]>(
    "meal_plan_entry?select=id,planned_on,meal,cooked_at,recipe_variant(id,recipe(title),recipe_version(content))" +
      `&household_id=eq.${householdId}` +
      `&planned_on=gte.${dates[0]}&planned_on=lte.${shift(dates.at(-1)!, 7)}` +
      "&recipe_variant.recipe_version.order=version.desc&recipe_variant.recipe_version.limit=1" +
      `&order=planned_on&limit=${PLAN_LIMIT}`,
  );
}

function shift(date: string, by: number): string {
  const day = new Date(`${date}T00:00:00Z`);
  day.setUTCDate(day.getUTCDate() + by);
  return day.toISOString().slice(0, 10);
}

function asFixedMeal(entry: PlanRow): FixedMeal[] {
  const variant = entry.recipe_variant;
  if (!variant) return [];
  return [{
    date: entry.planned_on,
    meal: entry.meal,
    title: variant.recipe.title,
    // What is cooked already has left the pantry.
    ingredients: entry.cooked_at
      ? []
      : variant.recipe_version[0]?.content.ingredients.map((i) => i.name) ?? [],
  }];
}

/** Favourites first, then the latest. One that breaks an eater's allergy isn't offered at all. */
async function loadSavedRecipes(
  db: Database,
  householdId: string,
  eaters: Eater[],
): Promise<SavedRecipe[]> {
  const rows = await db.get<{
    id: string;
    name: string;
    is_favourite: boolean;
    recipe: { title: string };
    recipe_version: { content: RecipeContent }[];
  }[]>(
    "recipe_variant?select=id,name,is_favourite,recipe(title),recipe_version(content)" +
      `&household_id=eq.${householdId}` +
      "&recipe_version.order=version.desc&recipe_version.limit=1" +
      `&order=is_favourite.desc,updated_at.desc&limit=${SAVED_RECIPES_LIMIT}`,
  );
  return rows.flatMap((row) => {
    const content = row.recipe_version[0]?.content;
    if (!content) return [];
    const { ingredients, steps } = content;
    if (findAllergyConflicts(ingredients, eaters, "", steps).length > 0) {
      return [];
    }
    return [{
      variantId: row.id,
      title: row.name === "Original"
        ? row.recipe.title
        : `${row.recipe.title} (${row.name})`,
      favourite: row.is_favourite,
      ingredients,
      steps,
    }];
  });
}
