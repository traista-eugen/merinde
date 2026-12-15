import { AiError, errorResponse } from "../_shared/ai/mod.ts";
import {
  type Backend,
  callerId,
  isMember,
  rpc,
  rpcErrorResponse,
} from "../_shared/receipts/backend.ts";
import { buildSavePayload } from "../_shared/receipts/save-payload.ts";

export interface SaveDeps {
  backend: Backend;
  /** For tests; defaults to the clock. */
  now?: () => Date;
}

interface SaveResult {
  receipt_id: string;
  pantry_items: number;
  aliases: number;
  prices: number;
}

/**
 * Saves a reviewed receipt (US-16). The caller must be signed in and a member of the household.
 * One database transaction adds the receipt and its lines, the food to the pantry, the fixes as
 * shared aliases and the anonymous prices (`save_receipt`). The body is what the review screen
 * shows, see `ReviewedReceipt`. Answers 409 `already_saved` when `receipt_id` was saved before.
 */
export async function handleSave(
  req: Request,
  deps: SaveDeps,
): Promise<Response> {
  if (req.method !== "POST") {
    return Response.json({ error: "method_not_allowed" }, { status: 405 });
  }
  try {
    const userId = await callerId(req, deps.backend);
    if (!userId) {
      return Response.json({ error: "unauthorized" }, { status: 401 });
    }

    let body: unknown;
    try {
      body = JSON.parse(await req.text());
    } catch {
      throw new AiError("bad_request", "The body isn't JSON");
    }
    const today = (deps.now?.() ?? new Date()).toISOString().slice(0, 10);
    const { householdId, receipt } = buildSavePayload(body, today);

    if (!await isMember(deps.backend, userId, householdId)) {
      return Response.json({ error: "forbidden" }, { status: 403 });
    }
    const saved = await rpc<SaveResult>(deps.backend, "save_receipt", {
      household: householdId,
      saved_by: userId,
      receipt,
    });
    return Response.json(saved);
  } catch (err) {
    return rpcErrorResponse(err) ?? errorResponse(err);
  }
}
