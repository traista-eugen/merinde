// pantry-parse (issue #8): a typed or dictated list becomes pantry items,
// each matched to a product in the shared catalogue when there is one close
// enough. The app shows them on a review screen, then saves them with the
// add_pantry_items() database function.
import { AiError, errorResponse } from "../_shared/ai/mod.ts";
import type { AiDeps } from "../_shared/ai/mod.ts";
import {
  type PantryItem,
  runPantryParse,
} from "../_shared/ai/tasks/pantry-parse.ts";
import {
  authenticateUser,
  callRpc,
  isHouseholdMember,
  isUuid,
  type UserDeps,
} from "../_shared/user.ts";

export interface PantryParseDeps extends UserDeps {
  ai?: AiDeps;
}

/** A catalogue product that an item was matched to. */
export interface ProductMatch {
  id: string;
  name: string;
  default_unit: string;
  /** 0.5 to 1; 1 is an exact name (ignoring case and diacritics). */
  score: number;
}

export interface MatchedItem extends PantryItem {
  /** Null when the catalogue has no close match; saving then adds a new product. */
  product: ProductMatch | null;
}

interface MatchRow {
  ordinal: number;
  product_id: string;
  canonical_name: string;
  default_unit: string;
  score: number;
}

/**
 * POST `{ household_id, text, locale, today, shopping_list? }` with the signed-in user's token.
 * `shopping_list: true` reads it as things to buy, household goods too (#13).
 * `today` is the user's local date (YYYY-MM-DD). Answers `{ items, usage }`,
 * without the model: households don't see which provider answered (#69).
 */
export async function handlePantryParse(
  req: Request,
  deps: PantryParseDeps,
): Promise<Response> {
  if (req.method !== "POST") {
    return Response.json({ error: "method_not_allowed" }, { status: 405 });
  }
  try {
    const caller = await authenticateUser(req, deps);
    if (!caller) {
      return Response.json({ error: "unauthorized" }, { status: 401 });
    }

    const body = await readBody(req);
    if (!isUuid(body.household_id)) {
      throw new AiError("bad_request", "household_id must be a UUID");
    }
    if (!await isHouseholdMember(caller, body.household_id, deps)) {
      return Response.json({ error: "forbidden" }, { status: 403 });
    }

    const result = await runPantryParse({
      locale: typeof body.locale === "string" ? body.locale : "en",
      householdId: body.household_id,
      text: body.text as string,
      today: body.today as string,
      isShoppingList: body.shopping_list === true,
    }, deps.ai);

    const matches = await matchProducts(
      caller,
      result.data.items.map((item) => item.name),
      deps,
    );
    const items: MatchedItem[] = result.data.items.map((item, index) => ({
      ...item,
      product: matches.get(index + 1) ?? null,
    }));
    return Response.json({ items, usage: result.usage });
  } catch (err) {
    return errorResponse(err);
  }
}

async function readBody(req: Request): Promise<Record<string, unknown>> {
  let body: unknown;
  try {
    body = await req.json();
  } catch {
    throw new AiError("bad_request", "The body isn't JSON");
  }
  if (typeof body !== "object" || body === null || Array.isArray(body)) {
    throw new AiError("bad_request", "The body must be a JSON object");
  }
  return body as Record<string, unknown>;
}

/**
 * Item position (1-based) to its product. A failed lookup is not worth losing
 * the parse for: the items come back unmatched and saving adds new products.
 */
async function matchProducts(
  caller: Parameters<typeof callRpc>[0],
  names: string[],
  deps: PantryParseDeps,
): Promise<Map<number, ProductMatch>> {
  const matches = new Map<number, ProductMatch>();
  if (names.length === 0) return matches;
  try {
    const rows = await callRpc<MatchRow[]>(
      caller,
      "match_products",
      { names },
      deps,
    );
    for (const row of rows) {
      matches.set(row.ordinal, {
        id: row.product_id,
        name: row.canonical_name,
        default_unit: row.default_unit,
        score: Math.round(row.score * 100) / 100,
      });
    }
  } catch (err) {
    console.error("[pantry-parse] product matching failed", err);
  }
  return matches;
}
