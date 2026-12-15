// recipe-generate (#3): writes a recipe from the cook's request and saves it
// as the "Original" variant, version 1. Docs: docs/architecture.md#ai-functions.
import type { Eater } from "../_shared/allergy.ts";
import { type AiDeps, AiError, errorResponse } from "../_shared/ai/mod.ts";
import {
  type PantryItem,
  requireDate,
  requireServings,
  requireText,
} from "../_shared/ai/tasks/recipe-common.ts";
import { runRecipeGenerate } from "../_shared/ai/tasks/recipe-generate.ts";

export interface RecipeGenerateDeps {
  /** The project URL, e.g. http://127.0.0.1:54321. */
  supabaseUrl: string;
  /** Used when the request carries no `apikey` header. */
  anonKey?: string;
  fetch?: typeof fetch;
  ai?: AiDeps;
  now?: () => Date;
}

/** What the cook asked for. Everything but `request` has a default. */
interface Body {
  request: string;
  locale: string;
  servings: number;
  usePantry: boolean;
  /** User ids of the members eating; everyone when omitted. */
  eaters?: string[];
  today: string;
}

const DEFAULT_SERVINGS = 4;
const PANTRY_LIMIT = 500;

interface MemberRow {
  household_id: string;
  user_id: string;
  display_name: string | null;
  diets: string[];
  allergies: string[];
}

interface PantryRow {
  product_id: string;
  quantity: number | null;
  unit: string | null;
  level: "have" | "low" | "out" | null;
  expires_on: string | null;
  product: { canonical_name: string } | null;
}

interface SavedIds {
  recipe_id: string;
  variant_id: string;
  version_id: string;
}

/** The household's data failed to load or save; nothing was saved. */
class DatabaseError extends Error {
  constructor(readonly status: number, message: string) {
    super(message);
  }
}

/**
 * POST with the signed-in user's token. The household, its members' diets and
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
  const token = /^Bearer\s+(\S+)$/i.exec(req.headers.get("authorization") ?? "")
    ?.[1];
  if (!token) return Response.json({ error: "unauthorized" }, { status: 401 });

  try {
    const body = parseBody(await req.text(), deps.now ?? (() => new Date()));
    const db = database(req, token, deps);

    const rows = await db.get<MemberRow[]>(
      "member?select=household_id,user_id,display_name,diets,allergies&order=joined_at",
    );
    // Row Level Security hides other households from a user token, but a token
    // that skips it would show them all: only the caller's own household counts.
    const caller = rows.find((m) => m.user_id === tokenSubject(token));
    if (!caller) {
      return Response.json({ error: "no_household" }, { status: 403 });
    }
    const householdId = caller.household_id;
    const members = rows.filter((m) => m.household_id === householdId);
    const eaters = chooseEaters(members, body.eaters);

    const pantry = body.usePantry
      ? await loadPantry(db, householdId)
      : undefined;

    const result = await runRecipeGenerate({
      locale: body.locale,
      householdId,
      request: body.request,
      servings: body.servings,
      eaters,
      pantry,
      today: body.today,
    }, deps.ai);

    const conflicts = result.allergyConflicts.length > 0;
    let saved: SavedIds | null = null;
    if (!conflicts) {
      const rows = await db.post<SavedIds[]>("rpc/create_recipe", {
        p_household_id: householdId,
        p_title: result.recipe.title,
        p_cover_colour: result.recipe.cover,
        p_content: result.recipe.content,
        p_change_note: changeNote(body.request),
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
      // Who the check was for, with the names the conflicts use.
      eaters: eaters.map(({ userId, name }) => ({ userId, name })),
      allergyConflicts: result.allergyConflicts,
      uncheckedAllergies: result.uncheckedAllergies,
    });
  } catch (err) {
    if (err instanceof DatabaseError) {
      console.error(`[recipe-generate] database: ${err.message}`);
      if (err.status === 401 || err.status === 403) {
        return Response.json({ error: "unauthorized" }, { status: 401 });
      }
      return Response.json({ error: "database" }, { status: 500 });
    }
    return errorResponse(err);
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

function parseBody(text: string, now: () => Date): Body {
  let json: Record<string, unknown>;
  try {
    json = JSON.parse(text);
  } catch {
    throw new AiError("bad_request", "The body isn't JSON");
  }
  if (json === null || typeof json !== "object" || Array.isArray(json)) {
    throw new AiError("bad_request", "The body must be a JSON object");
  }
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
    request: requireText(json.request, "request"),
    locale: (json.locale as string | undefined) ?? "en",
    servings: json.servings === undefined
      ? DEFAULT_SERVINGS
      : requireServings(json.servings),
    usePantry: (json.usePantry as boolean | undefined) ?? true,
    eaters: json.eaters as string[] | undefined,
    today: json.today === undefined
      ? now().toISOString().slice(0, 10)
      : requireDate(json.today, "today"),
  };
}

/** A member as the check and the reply name them. */
interface Eating extends Eater {
  userId: string;
}

/**
 * Everyone in the household, or the chosen members, who must belong to it.
 * A member without a name is numbered by their place in the household, so the
 * same member has the same label whoever else is eating.
 */
function chooseEaters(members: MemberRow[], chosen?: string[]): Eating[] {
  const named = members.map((m, i) => ({
    userId: m.user_id,
    name: m.display_name?.trim() || `Member ${i + 1}`,
    diets: m.diets,
    allergies: m.allergies,
  }));
  if (chosen === undefined) return named;
  return chosen.map((id) => {
    const member = named.find((m) => m.userId === id);
    if (!member) {
      throw new AiError(
        "bad_request",
        "eaters must be members of your household",
      );
    }
    return member;
  });
}

/** The `sub` claim. PostgREST has already verified the token by the time this is used. */
function tokenSubject(token: string): string | undefined {
  try {
    const payload = token.split(".")[1].replaceAll("-", "+").replaceAll(
      "_",
      "/",
    );
    const sub = JSON.parse(atob(payload)).sub;
    return typeof sub === "string" ? sub : undefined;
  } catch {
    return undefined;
  }
}

async function loadPantry(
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

interface Database {
  get<T>(path: string): Promise<T>;
  post<T>(path: string, body: unknown): Promise<T>;
}

/** PostgREST calls made as the signed-in user. */
function database(
  req: Request,
  token: string,
  deps: RecipeGenerateDeps,
): Database {
  const base = `${deps.supabaseUrl.replace(/\/+$/, "")}/rest/v1`;
  const headers: Record<string, string> = {
    authorization: `Bearer ${token}`,
    "content-type": "application/json",
  };
  const apikey = req.headers.get("apikey") ?? deps.anonKey;
  if (apikey) headers.apikey = apikey;
  const doFetch = deps.fetch ?? fetch;

  async function send<T>(path: string, init: RequestInit): Promise<T> {
    const res = await doFetch(`${base}/${path}`, {
      ...init,
      headers: { ...headers, ...init.headers },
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
    // RPCs that return a table come back as an array of rows.
    post: (path, body) =>
      send(path, { method: "POST", body: JSON.stringify(body) }),
  };
}
