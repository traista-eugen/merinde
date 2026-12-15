// The key under which a receipt line is remembered as an alias (decision 0005).
// "GARL 250G  2 x 5,49  10,98 B" and "GARL 250G  1 x 5,49  5,49 B" are the same product at the
// same chain, so prices, quantities and VAT letters must not be part of the key. Aliases are
// shared by every household, so the key also leaves out anything that looks like a code.
import { nonItemReason } from "../ai/tasks/personal-data.ts";

const MIN_LETTERS = 3;
const MAX_LENGTH = 80;
/** "250g", "1l", "6x330ml": a pack size. Any other mix of letters and digits is a code. */
const PACK_SIZE = /^\d{1,4}(?:x\d{1,4})?[a-z]{1,3}$/;
/** "m10": a word with a short number, such as an egg size. */
const WORD_WITH_NUMBER = /^[a-z]+\d{1,2}$/;

/**
 * Lowercase, no diacritics, only the words that name the product: pure numbers (quantities,
 * prices), single letters (VAT class, the "x" in "2 x") and codes are
 * dropped. Null when too little is left to identify a product, or when the line is a card,
 * loyalty, staff or contact line, which must never be shared.
 */
export function aliasKey(rawText: string): string | null {
  if (nonItemReason(rawText)) return null;
  const words = rawText
    .normalize("NFD")
    .replace(/\p{M}/gu, "")
    .toLowerCase()
    .split(/[^\p{L}\p{N}]+/u)
    .filter((word) => keepWord(word));
  const key = words.join(" ");
  const letters = key.replace(/[^\p{L}]/gu, "").length;
  if (letters < MIN_LETTERS || key.length > MAX_LENGTH) return null;
  return key;
}

function keepWord(word: string): boolean {
  if (!/\p{L}/u.test(word)) return false; // a number
  if (word.length === 1) return false; // "x", a VAT letter
  if (!/\d/.test(word)) return true;
  return PACK_SIZE.test(word) || WORD_WITH_NUMBER.test(word);
}
