// What every recipe function needs: the caller's household, who is eating, the
// pantry and the recipe itself, read with the caller's own token so Row Level
// Security applies. Docs: docs/architecture.md#ai-functions.
import type { Eater } from "./allergy.ts";
import { AiError, errorResponse } from "./ai/mod.ts";
import {
  type CurrentRecipe,
  type PantryItem,
  type RecipeContent,
  requireDate,
} from "./ai/tasks/recipe-common.ts";
import { type Caller, isUuid, type UserDeps } from "./user.ts";

const PANTRY_LIMIT = 500;
const DB_TIMEOUT_MS = 10_000;

/** The options every recipe function takes. All have defaults. */
export interface KitchenOptions {
  locale: string;
  usePantry: boolean;
  /** User ids of the members eating; everyone when omitted. */
  eaters?: string[];
  today: string;
}

export function parseObject(text: string): Record<string, unknown> {
  let json: Record<string, unknown>;
  try {
    json = JSON.parse(text);
  } catch {
    throw new AiError("bad_request", "The body isn't JSON");
  }
  if (json === null || typeof json !== "object" || Array.isArray(json)) {
    throw new AiError("bad_request", "The body must be a JSON object");
  }
  return json;
}

export function parseOptions(
  json: Record<string, unknown>,
  now: () => Date = () => new Date(),
): KitchenOptions {
  if (json.usePantry !== undefined && typeof json.usePantry !== "boolean") {
    throw new AiError("bad_request", "usePantry must be true or false");
  }
  if (
    json.eaters !== undefined &&
    (!Array.isArray(json.eaters) || json.eaters.length === 0 ||
      !json.eaters.every((e) => typeof e === "string"))
  ) {
    throw new AiError("bad_request", "eaters must list member user ids");
  }
  if (json.locale !== undefined && typeof json.locale !== "string") {
    throw new AiError("bad_request", "locale must be a string");
  }
  return {
    locale: (json.locale as string | undefined) ?? "en",
    usePantry: (json.usePantry as boolean | undefined) ?? true,
    eaters: json.eaters as string[] | undefined,
    today: json.today === undefined
      ? now().toISOString().slice(0, 10)
      : requireDate(json.today, "today"),
  };
}

/** The variant to work from, and the version of it the cook is looking at. */
export function parseSource(
  json: Record<string, unknown>,
): { variantId: string; version: number } {
  if (!isUuid(json.variantId)) {
    throw new AiError("bad_request", "variantId must be a variant's id");
  }
  if (!Number.isInteger(json.version) || (json.version as number) < 1) {
    throw new AiError(
      "bad_request",
      "version must be the version number on screen",
    );
  }
  return { variantId: json.variantId, version: json.version as number };
}

interface MemberRow {
  household_id: string;
  user_id: string;
  display_name: string | null;
  diets: string[];
  allergies: string[];
}

/** A member as the check and the reply name them. */
export interface Eating extends Eater {
  userId: string;
}

export interface Household {
  id: string;
  /** In the order they joined. */
  members: Eating[];
}

/** The caller's household, or null when they have none. */
export async function loadHousehold(
  db: Database,
  caller: Caller,
): Promise<Household | null> {
  const rows = await db.get<MemberRow[]>(
    "member?select=household_id,user_id,display_name,diets,allergies&order=joined_at",
  );
  // Row Level Security hides other households from the user, but a household
  // is only trusted through the caller's own member row.
  const own = rows.find((m) => m.user_id === caller.userId);
  if (!own) return null;
  // A member without a name is numbered by their place in the household, so the
  // same member has the same label whoever else is eating.
  const members = rows.filter((m) => m.household_id === own.household_id).map(
    (m, i) => ({
      userId: m.user_id,
      name: m.display_name?.trim() || `Member ${i + 1}`,
      diets: m.diets,
      allergies: m.allergies,
    }),
  );
  return { id: own.household_id, members };
}

/** Everyone in the household, or the chosen members, who must belong to it. */
export function chooseEaters(members: Eating[], chosen?: string[]): Eating[] {
  if (chosen === undefined) return members;
  return chosen.map((id) => {
    const member = members.find((m) => m.userId === id);
    if (!member) {
      throw new AiError(
        "bad_request",
        "eaters must be members of your household",
      );
    }
    return member;
  });
}

/** Who the check was for, with the names the conflicts use. */
export function eatersReply(eaters: Eating[]) {
  return eaters.map(({ userId, name }) => ({ userId, name }));
}

interface PantryRow {
  product_id: string;
  quantity: number | null;
  unit: string | null;
  level: "have" | "low" | "out" | null;
  expires_on: string | null;
  product: { canonical_name: string } | null;
}

export async function loadPantry(
  db: Database,
  householdId: string,
): Promise<PantryItem[]> {
  const rows = await db.get<PantryRow[]>(
    `pantry_item?select=product_id,quantity,unit,level,expires_on,product(canonical_name)` +
      `&household_id=eq.${householdId}&limit=${PANTRY_LIMIT}`,
  );
  return rows.flatMap((row) =>
    row.product
      ? [{
        productId: row.product_id,
        name: row.product.canonical_name,
        quantity: row.quantity,
        unit: row.unit,
        level: row.level,
        expiresOn: row.expires_on,
      }]
      : []
  );
}

/** A variant at its latest version. */
export interface SourceRecipe extends CurrentRecipe {
  recipeId: string;
  variantId: string;
  version: number;
}

/** The variant with its latest version, or null when the household has no such variant. */
export async function loadVariant(
  db: Database,
  householdId: string,
  variantId: string,
): Promise<SourceRecipe | null> {
  const [row] = await db.get<{
    id: string;
    name: string;
    recipe_id: string;
    recipe: { title: string };
    recipe_version: { version: number; content: RecipeContent }[];
  }[]>(
    `recipe_variant?select=id,name,recipe_id,recipe(title),recipe_version(version,content)` +
      `&id=eq.${variantId}&household_id=eq.${householdId}` +
      `&recipe_version.order=version.desc&recipe_version.limit=1`,
  );
  const latest = row?.recipe_version[0];
  if (!latest) return null;
  return {
    recipeId: row.recipe_id,
    variantId: row.id,
    title: row.recipe.title,
    variantName: row.name,
    version: latest.version,
    content: latest.content,
  };
}

/** The household's data failed to load or save; nothing was saved. */
export class DatabaseError extends Error {
  constructor(readonly status: number, message: string) {
    super(message);
  }
}

export interface Database {
  get<T>(path: string): Promise<T>;
  /** An RPC that returns a table, or an insert: both come back as an array of rows. */
  post<T>(path: string, body: unknown): Promise<T>;
}

/** PostgREST calls made as the signed-in user. */
export function database(caller: Caller, deps: UserDeps): Database {
  const base = `${deps.supabaseUrl.replace(/\/+$/, "")}/rest/v1`;
  const doFetch = deps.fetch ?? fetch;

  async function send<T>(path: string, init: RequestInit): Promise<T> {
    const res = await doFetch(`${base}/${path}`, {
      ...init,
      headers: {
        ...caller.headers,
        "content-type": "application/json",
        prefer: "return=representation",
      },
      signal: AbortSignal.timeout(DB_TIMEOUT_MS),
    });
    if (!res.ok) {
      throw new DatabaseError(
        res.status,
        `${init.method} ${path.split("?")[0]}: HTTP ${res.status} ${await res
          .text()}`,
      );
    }
    return await res.json() as T;
  }
  return {
    get: (path) => send(path, { method: "GET" }),
    post: (path, body) =>
      send(path, { method: "POST", body: JSON.stringify(body) }),
  };
}

/** The reply for anything thrown. Database details go to the log, never to the app. */
export function failure(name: string, err: unknown): Response {
  if (err instanceof DatabaseError) {
    console.error(`[${name}] database: ${err.message}`);
    if (err.status === 401 || err.status === 403) {
      return Response.json({ error: "unauthorized" }, { status: 401 });
    }
    return Response.json({ error: "database" }, { status: 500 });
  }
  return errorResponse(err);
}
