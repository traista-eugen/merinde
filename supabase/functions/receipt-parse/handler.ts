import { type AiDeps, AiError, errorResponse } from "../_shared/ai/mod.ts";
import {
  type CandidateProduct,
  MAX_CANDIDATES,
  MAX_RECEIPT_PHOTOS,
  type ReceiptLine,
  type ReceiptParseResult,
  runReceiptParse,
} from "../_shared/ai/tasks/receipt-parse.ts";
import { aliasKey } from "../_shared/receipts/alias.ts";
import {
  type Backend,
  callerId,
  downloadPhoto,
  isMember,
  rpc,
} from "../_shared/receipts/backend.ts";
import { photoInFolder } from "../_shared/receipts/save-payload.ts";

export interface ParseDeps {
  backend: Backend;
  ai?: AiDeps;
}

/** How a line's product was found: the shared aliases, the AI's pick, or no match (a new product). */
export type MatchSource = "alias" | "ai" | "new";

export interface ParsedLine extends ReceiptLine {
  match: MatchSource;
  /** For the review screen; null when `match` is "new". */
  product: { id: string; name: string } | null;
}

export interface ParsedReceipt extends Omit<ReceiptParseResult, "lines"> {
  lines: ParsedLine[];
}

interface AliasRow {
  raw_text: string;
  product_id: string;
  canonical_name: string;
}

/**
 * POST `{household_id, photo_paths, locale, today}`: reads photos already uploaded to the
 * household's folder of the receipts bucket (US-16). The AI reads the receipt and picks products
 * from the catalogue; then every line with a known alias at that shop chain takes the alias's
 * product instead, so what households have corrected beats the AI's guess. Saves nothing: the
 * review screen shows the result, and receipt-save stores what the user confirms.
 */
export async function handleParse(
  req: Request,
  deps: ParseDeps,
): Promise<Response> {
  if (req.method !== "POST") {
    return Response.json({ error: "method_not_allowed" }, { status: 405 });
  }
  try {
    const userId = await callerId(req, deps.backend);
    if (!userId) {
      return Response.json({ error: "unauthorized" }, { status: 401 });
    }

    const request = parseRequest(await req.text());
    if (!await isMember(deps.backend, userId, request.householdId)) {
      return Response.json({ error: "forbidden" }, { status: 403 });
    }

    const photos = await Promise.all(
      request.photoPaths.map((path) => downloadPhoto(deps.backend, path)),
    );
    const candidates = await rpc<{ id: string; canonical_name: string }[]>(
      deps.backend,
      "receipt_candidates",
      { max_rows: MAX_CANDIDATES },
    );
    const known: CandidateProduct[] = candidates.map((c) => ({
      id: c.id,
      name: c.canonical_name,
    }));

    const result = await runReceiptParse({
      locale: request.locale,
      householdId: request.householdId,
      images: photos.map((p) => ({
        type: "image" as const,
        base64: p.base64,
        mimeType: p.mimeType,
      })),
      today: request.today,
      candidates: known,
    }, deps.ai);

    const parsed = await matchAliases(deps.backend, result.data, known);
    return Response.json({
      ...parsed,
      model: result.model,
      usage: result.usage,
    });
  } catch (err) {
    return errorResponse(err);
  }
}

/** Replaces the AI's pick with the shared alias, where the chain has one for the line. */
export async function matchAliases(
  backend: Backend,
  receipt: ReceiptParseResult,
  candidates: CandidateProduct[],
): Promise<ParsedReceipt> {
  const names = new Map(candidates.map((c) => [c.id, c.name]));
  const keys = receipt.lines.map((line) => aliasKey(line.raw_text));
  const wanted = [...new Set(keys.filter((k): k is string => k !== null))];

  const aliases = new Map<string, { id: string; name: string }>();
  if (receipt.shop.chain && wanted.length > 0) {
    const rows = await rpc<AliasRow[]>(backend, "match_receipt_aliases", {
      chain_name: receipt.shop.chain,
      keys: wanted,
    });
    for (const row of rows) {
      aliases.set(row.raw_text, {
        id: row.product_id,
        name: row.canonical_name,
      });
    }
  }

  const lines = receipt.lines.map((line, i): ParsedLine => {
    const key = keys[i];
    const alias = key === null ? undefined : aliases.get(key);
    if (alias) {
      return {
        ...line,
        product_id: alias.id,
        new_product_name: null,
        match: "alias",
        product: alias,
      };
    }
    if (line.product_id !== null) {
      return {
        ...line,
        match: "ai",
        product: {
          id: line.product_id,
          name: names.get(line.product_id) ?? line.name,
        },
      };
    }
    return { ...line, match: "new", product: null };
  });
  return { ...receipt, lines };
}

interface ParseRequest {
  householdId: string;
  photoPaths: string[];
  locale: string;
  today: string;
}

function parseRequest(text: string): ParseRequest {
  let body: Record<string, unknown>;
  try {
    body = JSON.parse(text);
  } catch {
    throw new AiError("bad_request", "The body isn't JSON");
  }
  if (typeof body !== "object" || body === null) {
    throw new AiError("bad_request", "The body must be an object");
  }
  if (
    typeof body.household_id !== "string" ||
    !/^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$/i.test(
      body.household_id,
    )
  ) {
    throw new AiError("bad_request", "household_id must be a UUID");
  }
  const household = body.household_id.toLowerCase();
  const paths = body.photo_paths;
  if (
    !Array.isArray(paths) || paths.length === 0 ||
    paths.length > MAX_RECEIPT_PHOTOS
  ) {
    throw new AiError(
      "bad_request",
      `photo_paths must list 1 to ${MAX_RECEIPT_PHOTOS} photos`,
    );
  }
  for (const path of paths) {
    if (typeof path !== "string" || !photoInFolder(path, household)) {
      throw new AiError(
        "bad_request",
        "Each photo must be a file in the household's folder: <household_id>/<file>",
      );
    }
  }
  if (typeof body.today !== "string") {
    throw new AiError("bad_request", "today must be a date like 2026-11-04");
  }
  const locale = typeof body.locale === "string" ? body.locale : "en";
  return {
    householdId: household,
    photoPaths: paths as string[],
    locale,
    today: body.today,
  };
}
