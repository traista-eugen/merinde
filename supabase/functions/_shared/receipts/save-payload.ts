// Checks a reviewed receipt from the app and turns it into what the `save_receipt` database function
// takes (supabase/migrations/20261215120000_receipt_scan.sql). Nothing from the app is trusted: the
// aliases and prices that reach every household are worked out here, and the free text is scrubbed
// again, as receipt-parse did (decision 0005, "Personal data is never stored").
import { AiError } from "../ai/mod.ts";
import { nonItemReason, scrubFreeText } from "../ai/tasks/personal-data.ts";
import {
  addDays,
  isCalendarDate,
  roundTo,
  tidy,
} from "../ai/tasks/scan-common.ts";
import { RECEIPT_UNITS, type ReceiptUnit } from "../ai/tasks/receipt-parse.ts";
import { aliasKey } from "./alias.ts";

export const MAX_SAVE_LINES = 120;
const MAX_MONEY = 1_000_000;
const MAX_QUANTITY = 100_000;
const UUID = /^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$/i;

/** One line as the review screen sends it back. */
export interface ReviewedLine {
  raw_text: string;
  quantity: number | null;
  unit: ReceiptUnit | null;
  /** Price of one unit as printed, if it was. */
  unit_price: number | null;
  regular_price: number | null;
  /** Paid for the line, after its discounts. */
  paid_price: number;
  discount: number | null;
  loyalty_card_needed: boolean;
  pack_size: { amount: number; unit: ReceiptUnit } | null;
  /** False: spending only, nothing goes to the pantry, the catalogue or prices. */
  is_food: boolean;
  /** Exactly one of these two on a food line. */
  product_id: string | null;
  new_product_name: string | null;
  /** The user changed the match on the review screen: teach it to everyone. */
  corrected: boolean;
}

export interface ReviewedReceipt {
  household_id: string;
  /** Made by the app, so a retried save is recognised instead of saved twice. */
  receipt_id?: string | null;
  /** In the receipts bucket: `<household_id>/<file>`. */
  photo_path?: string | null;
  shop: { chain: string; branch: string | null; country?: string | null };
  /** YYYY-MM-DD */
  date: string;
  currency: string;
  total: number | null;
  lines: ReviewedLine[];
}

export interface PriceForPool {
  price_paid: number;
  regular_price: number | null;
  unit_price: number;
  price_unit: "kg" | "l" | "pc";
}

/** The argument of `save_receipt`. */
export interface SavePayload {
  id: string | null;
  photo_path: string | null;
  purchased_on: string;
  total: number | null;
  currency: string;
  shop: { chain: string; branch: string | null; country: string };
  lines: SaveLine[];
}

export interface SaveLine {
  raw_text: string;
  quantity: number;
  unit: ReceiptUnit;
  unit_price: number;
  discount: number;
  loyalty_card_needed: boolean;
  is_food: boolean;
  product_id: string | null;
  new_product_name: string | null;
  /** Set only for a line the user fixed. */
  alias_key: string | null;
  stock: { quantity: number; unit: ReceiptUnit } | null;
  price: PriceForPool | null;
}

const bad = (message: string) => new AiError("bad_request", message);

/**
 * Validates the app's receipt and builds the database payload. `today` is the server's date; a
 * receipt dated tomorrow still passes, for phones ahead of it.
 */
export function buildSavePayload(
  input: unknown,
  today: string,
): { householdId: string; receipt: SavePayload } {
  const r = obj(input, "The receipt");
  const photoPath = optionalString(r.photo_path, "photo_path");
  const household = uuid(r.household_id, "household_id");
  if (photoPath && !photoInFolder(photoPath, household)) {
    throw bad("photo_path must be a file in the household's folder");
  }
  const receiptId = r.receipt_id == null
    ? null
    : uuid(r.receipt_id, "receipt_id");

  const shop = obj(r.shop, "shop");
  const chain = scrubbed(shop.chain, "chain", "The shop's chain");
  if (!chain) throw bad("The shop's chain is needed");
  const branchText = optionalString(shop.branch, "branch");
  const branch = branchText
    ? scrubFreeText(tidy(branchText), "branch") || null
    : null;
  const country = shop.country == null ? "RO" : String(shop.country);
  if (!/^[A-Z]{2}$/.test(country)) {
    throw bad("The shop's country must be like RO");
  }

  if (!isCalendarDate(r.date)) throw bad("date must be like 2026-11-04");
  if (r.date > addDays(today, 1)) {
    throw bad("The receipt can't be from the future");
  }
  if (typeof r.currency !== "string" || !/^[A-Z]{3}$/.test(r.currency)) {
    throw bad("currency must be a code like RON");
  }
  const total = r.total == null ? null : money(r.total, "total");

  if (!Array.isArray(r.lines) || r.lines.length === 0) {
    throw bad("The receipt has no lines");
  }
  if (r.lines.length > MAX_SAVE_LINES) {
    throw bad(`At most ${MAX_SAVE_LINES} lines per receipt`);
  }
  const lines = r.lines.map((line, i) => buildLine(line, i + 1));

  return {
    householdId: household,
    receipt: {
      id: receiptId,
      photo_path: photoPath,
      purchased_on: r.date,
      total,
      currency: r.currency,
      shop: { chain, branch, country },
      lines,
    },
  };
}

function buildLine(input: unknown, no: number): SaveLine {
  const l = obj(input, `Line ${no}`);
  const where = `Line ${no}`;
  const rawText = typeof l.raw_text === "string" ? tidy(l.raw_text) : "";
  if (!rawText || rawText.length > 200) {
    throw bad(`${where}: raw_text must be 1 to 200 characters`);
  }
  // A card, loyalty, staff or contact line is not a purchase, whoever sent it.
  if (nonItemReason(rawText)) {
    throw bad(
      `${where} looks like personal data (a card, loyalty or contact line): remove it`,
    );
  }
  const quantity = l.quantity == null
    ? 1
    : positive(l.quantity, `${where}: quantity`);
  const unit = l.unit == null
    ? "pc"
    : oneOf(l.unit, RECEIPT_UNITS, `${where}: unit`);
  const paid = money(l.paid_price, `${where}: paid_price`);
  const discount = l.discount == null
    ? 0
    : money(l.discount, `${where}: discount`);
  const regular = l.regular_price == null
    ? roundTo(paid + discount, 2)
    : money(l.regular_price, `${where}: regular_price`);
  const printedUnitPrice = l.unit_price == null
    ? null
    : money(l.unit_price, `${where}: unit_price`);
  const pack = l.pack_size == null ? null : packSize(l.pack_size, where);
  const isFood = l.is_food === true;
  const productId = l.product_id == null
    ? null
    : uuid(l.product_id, `${where}: product_id`);
  const nameText = l.new_product_name == null
    ? null
    : String(l.new_product_name);
  const newName = nameText === null
    ? null
    : scrubFreeText(tidy(nameText), "name") || null;
  if (nameText !== null && newName === null && productId === null && isFood) {
    throw bad(`${where}: new_product_name has no usable text`);
  }

  if (isFood) {
    if ((productId === null) === (newName === null)) {
      throw bad(
        `${where}: a food line needs a product_id or a new_product_name, not both or neither`,
      );
    }
  }

  const unitPrice = printedUnitPrice ?? roundTo(regular / quantity, 2);
  const corrected = isFood && l.corrected === true;
  return {
    raw_text: rawText,
    quantity,
    unit,
    unit_price: unitPrice,
    discount,
    loyalty_card_needed: l.loyalty_card_needed === true,
    is_food: isFood,
    product_id: isFood ? productId : null,
    new_product_name: isFood ? newName : null,
    alias_key: corrected ? aliasKey(rawText) : null,
    stock: isFood ? stockOf(quantity, unit, pack) : null,
    price: isFood
      ? priceOf({ paid, regular, discount, quantity, unit, pack })
      : null,
  };
}

/** What goes into the pantry: "2 x 250 g" is 500 g. */
export function stockOf(
  quantity: number,
  unit: ReceiptUnit,
  pack: { amount: number; unit: ReceiptUnit } | null,
): { quantity: number; unit: ReceiptUnit } {
  if (unit === "pc" && pack) {
    return { quantity: roundTo(quantity * pack.amount, 3), unit: pack.unit };
  }
  return { quantity, unit };
}

interface PriceSource {
  paid: number;
  regular: number;
  discount: number;
  quantity: number;
  unit: ReceiptUnit;
  pack: { amount: number; unit: ReceiptUnit } | null;
}

/**
 * The anonymous price observation for a line (see the price_observation columns): the price of one
 * piece, or of one kg / litre when sold by weight, and the price per kg / litre / piece so pack
 * sizes compare. Null for a free line, which says nothing about the shop's prices.
 */
export function priceOf(s: PriceSource): PriceForPool | null {
  if (s.paid <= 0 || s.quantity <= 0) return null;
  const paid = per(s.paid, s);
  const regular = s.discount > 0 && s.regular > s.paid
    ? per(s.regular, s)
    : null;
  return {
    price_paid: paid.price,
    regular_price: regular ? regular.price : null,
    unit_price: paid.unitPrice,
    price_unit: paid.unit,
  };
}

function per(
  amount: number,
  s: PriceSource,
): { price: number; unitPrice: number; unit: "kg" | "l" | "pc" } {
  // Sold by weight or volume: the quantity is the weight.
  if (s.unit !== "pc") {
    const inBase = s.unit === "g" || s.unit === "ml"
      ? s.quantity / 1000
      : s.quantity;
    const price = roundTo(amount / inBase, 2);
    return {
      price,
      unitPrice: roundTo(amount / inBase, 4),
      unit: baseUnit(s.unit),
    };
  }
  const piece = amount / s.quantity;
  const pack = s.pack;
  if (!pack) {
    return {
      price: roundTo(piece, 2),
      unitPrice: roundTo(piece, 4),
      unit: "pc",
    };
  }
  const packInBase = pack.unit === "g" || pack.unit === "ml"
    ? pack.amount / 1000
    : pack.amount;
  return {
    price: roundTo(piece, 2),
    unitPrice: roundTo(piece / packInBase, 4),
    unit: baseUnit(pack.unit),
  };
}

function baseUnit(unit: ReceiptUnit): "kg" | "l" | "pc" {
  return unit === "g" || unit === "kg"
    ? "kg"
    : unit === "ml" || unit === "l"
    ? "l"
    : "pc";
}

/** The same rule as the database's receipt_photo_in_household_folder. */
export function photoInFolder(path: string, household: string): boolean {
  return new RegExp(`^${household}(/[A-Za-z0-9_-][A-Za-z0-9._-]*)+$`).test(
    path,
  );
}

function obj(value: unknown, what: string): Record<string, unknown> {
  if (typeof value !== "object" || value === null || Array.isArray(value)) {
    throw bad(`${what} must be an object`);
  }
  return value as Record<string, unknown>;
}

function uuid(value: unknown, what: string): string {
  if (typeof value !== "string" || !UUID.test(value)) {
    throw bad(`${what} must be a UUID`);
  }
  return value.toLowerCase();
}

function optionalString(value: unknown, what: string): string | null {
  if (value == null || value === "") return null;
  if (typeof value !== "string" || value.length > 200) {
    throw bad(`${what} must be text of up to 200 characters`);
  }
  return value;
}

function scrubbed(value: unknown, field: "chain", what: string): string {
  if (typeof value !== "string" || value.length > 60) {
    throw bad(`${what} must be text of up to 60 characters`);
  }
  return scrubFreeText(tidy(value), field);
}

function money(value: unknown, what: string): number {
  if (
    typeof value !== "number" || !Number.isFinite(value) || value < 0 ||
    value > MAX_MONEY
  ) {
    throw bad(`${what} must be an amount between 0 and ${MAX_MONEY}`);
  }
  return roundTo(value, 2);
}

function positive(value: unknown, what: string): number {
  if (
    typeof value !== "number" || !Number.isFinite(value) ||
    value > MAX_QUANTITY ||
    roundTo(value, 3) <= 0
  ) {
    throw bad(`${what} must be above 0`);
  }
  return roundTo(value, 3);
}

function oneOf<T extends string>(
  value: unknown,
  allowed: readonly T[],
  what: string,
): T {
  if (
    typeof value !== "string" || !(allowed as readonly string[]).includes(value)
  ) {
    throw bad(`${what} must be one of ${allowed.join(", ")}`);
  }
  return value as T;
}

function packSize(
  value: unknown,
  where: string,
): { amount: number; unit: ReceiptUnit } {
  const p = obj(value, `${where}: pack_size`);
  return {
    amount: positive(p.amount, `${where}: pack_size.amount`),
    unit: oneOf(p.unit, RECEIPT_UNITS, `${where}: pack_size.unit`),
  };
}
