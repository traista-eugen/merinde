// Keeps personal data from a receipt out of what receipt-parse returns (issue
// #16, decision 0005). The prompt already forbids it; this is the second line
// of defence. It works by the role of a line, not by scanning every line for
// keywords:
//
// - A line the parse ties to a purchased item (receipt-parse checks it has a
//   price) is a product line. Its text is kept as printed. Brand words such
//   as MEGA, XTRA, CLUB, PLATA, PAN or VISA, shop own-brand names, barcodes
//   and article numbers on it are not personal data.
// - `nonItemReason` guards that decision: a line the model labelled as an
//   item but that is really a card-terminal, loyalty, staff, customer or
//   contact line is dropped whole. Nothing of it is stored.
// - Header and footer lines are never returned as text. The few free-text
//   fields that remain (shop chain and branch, discount label, product names)
//   go through `scrubFreeText`, a small strict scrubber.

export type PersonalDataKind =
  | "card"
  | "iban"
  | "email"
  | "phone"
  | "national_id"
  | "loyalty"
  | "staff";

const LETTER = "a-zăâîșşțţ";
const EMAIL = /[\w.+-]+@[\w-]+(?:\.[\w-]+)+/g;

// Staff and customer labels: the rest of the line is a name.
const STAFF: RegExp[] = [
  // "Casier: Ioana P.", "CASIERITEI ANA", "Operatoare: Ana", "Operator 12",
  // "Vânzătoare: Elena", "VANZ: ION", "LUCRATOR COMERCIAL: ANA", "OP: Maria".
  new RegExp(
    String
      .raw`(?<![${LETTER}0-9])(?:(?:casier(?:a|ă|ul|ului|i[tțţ](?:a|ă|ei))?|cashier|operato(?:r|rul|are|area)|v[aâ]nz[aă]to(?:r|are)(?:ul|ea)?|lucr[aă]to(?:r|are)(?:\s+comercial[aă]?)?)(?![${LETTER}0-9])|(?:op|v[aâ]nz)\s*[:.]).*$`,
    "gim",
  ),
  // "Bon emis de Ioana Popescu", "Ati fost servit de Dan", "Servit: Dan",
  // "V-a servit: Ana", "Served by Ana".
  /\b(?:emis|eliberat|[iî]ntocmit|operat|(?:de)?servi[tț][aăie]?)\s+de(?![a-z]).*$|\b(?:de)?servi[tț][aăie]?\s*:.*$|\bv-?\s?a\s+servit(?![a-z]).*$|\b(?:served|issued)\s+by(?![a-z]).*$/gim,
  /\b(?:client|customer|nume|name|titular|cump[aă]r[aă]tor)\s*:.*$/gim,
  // "Client Popescu Ion", "Client fidel Popescu Ion": a line that opens with
  // the customer, no colon. "Client fidel -2,00" has no name.
  new RegExp(
    String
      .raw`^\s*(?:client|customer|cump[aă]r[aă]tor)(?:ul)?\s+(?:fidel\s+)?(?!(?:fidel|card|nr|cod|id)(?![${LETTER}]))[${LETTER}]{2,}.*$`,
    "gim",
  ),
];

/** Shapes that are personal wherever they stand, in the order they are cut. */
const SHAPES: {
  kind: PersonalDataKind;
  pattern: RegExp;
  /** The leading part of the match that is personal, or null for none. */
  take?: (match: string) => string | null;
}[] = [
  { kind: "email", pattern: EMAIL },
  {
    // The shape alone also fits product text ("XL40 SPAL AUTO COLOR"), so the
    // IBAN check digits must be right.
    kind: "iban",
    pattern:
      /(?<![A-Za-z0-9])[A-Z]{2}\d{2}(?: ?[A-Z0-9]{4}){3,7}(?: ?[A-Z0-9]{1,4})?(?![A-Za-z0-9])/g,
    take: ibanPrefix,
  },
  {
    // 4-4-4-4 groups: "4111 1111 1111 1111", "**** **** **** 1234". With a
    // mask it is a card; all digits must pass the card checksum, or a product
    // line such as "OUA M 10BUC 2026 1028 1200 5" would be taken for one.
    kind: "card",
    pattern:
      /(?<![\w*#•])(?:[0-9Xx*#•]{4}[ -]){2,3}[0-9Xx*#•]{1,4}(?![\w*#•])/g,
    take: (match) =>
      /[^\d -]/.test(match) || isCardNumber(match) ? match : null,
  },
  {
    // Amex 4-6-5, and a bare run of card length.
    kind: "card",
    pattern: /(?<!\d)(?:\d{4}[ -]\d{6}[ -]\d{5}|\d{15,19})(?!\d)/g,
    take: (match) => isCardNumber(match) ? match : null,
  },
  {
    // A mask and the digits it leaves: "************1111", "411111******1111",
    // "***1234", "**34", "xxxx5678", "...1234", "**** 1234".
    kind: "card",
    pattern:
      /(?<![\w*#•.])(?:\d{4,6})?(?:[*•]+|#{2,}|x{2,}|\.{2,})[*#•x]*(?:[ -]?\d{2,4})(?![\w*#•]|[.,]\d)/gi,
  },
  {
    // A mask with no digits left at all: "****", "XXXXXXXX".
    kind: "card",
    pattern: /(?<![\w*#•])(?:[*#•]{4,}|X{4,})(?![\w*#•])/g,
  },
  {
    // Romanian personal ID (CNP): a 13-digit run with the right structure and
    // control digit that is not a valid EAN-13 barcode.
    kind: "national_id",
    pattern: /(?<!\d)\d{13}(?!\d)/g,
    take: (match) => isCnp(match) ? match : null,
  },
];

// On a product line a 10-digit article number looks like a phone number, so
// there a phone needs its label or its country code.
const LABELLED_PHONE =
  /(?<![a-z])(?:tel(?:efon)?|mobil|fax)(?![a-z])[\s.:]*[+(]?\d|(?<![\d+])(?:\+|00)40[ .\-\/(]*[237]\d/i;
const CONTACT_LINE = /^\s*(?:tel(?:efon)?|mobil|fax|e-?mail|www)(?![a-z])/i;

/**
 * Why a line the model returned as an item is not one: it carries personal
 * data in a shape of its own, or it is a staff, customer, contact,
 * card-terminal or loyalty line. Null for a product line. Brand words on a
 * product line ("APA PLATA", "MEGA PACK", "SALAM VISA") never count.
 */
export function nonItemReason(text: string): PersonalDataKind | null {
  for (const line of text.split("\n")) {
    const words = lineWords(line);
    if (isLoyaltyLine(words)) return "loyalty";
    if (isTerminalLine(words)) return "card";
  }
  for (const pattern of STAFF) if (matches(pattern, text)) return "staff";
  for (const { kind, pattern, take } of SHAPES) {
    for (const match of text.matchAll(pattern)) {
      if (!take || take(match[0]) !== null) return kind;
    }
  }
  if (LABELLED_PHONE.test(text) || CONTACT_LINE.test(text)) return "phone";
  return null;
}

function matches(pattern: RegExp, text: string): boolean {
  pattern.lastIndex = 0;
  return pattern.test(text);
}

const AMOUNT = "amount\u0001";
const UNIT = String
  .raw`(?:g|gr|kg|ml|l|cl|buc|bucati|buc[aă][tț]i|pcs|lei|ron|eur|euro|%)`;
/** "1000ML", "0.75L", "6X330ML", "100LEI", "1000 G" once joined. */
const SIZE = new RegExp(`^(?:\\d+x)?\\d+(?:[.,]\\d+)?${UNIT}$`, "i");
const UNIT_WORD = new RegExp(`^(?:${UNIT}|x)$`, "i");

/**
 * The line as lower-case words, split on spaces and on punctuation, so
 * digits glued to a label ("CARD NR.1234", "VISA/1234", "ID:AB12/CD34",
 * "<2700012345678>") stand alone. Amounts become one placeholder word, and
 * sizes stay whole.
 */
function lineWords(line: string): string[] {
  return line.toLowerCase()
    .replace(/\d+[.,]\d+(?=\s?[a-z%])/g, (size) => size.replace(/[.,]/, "_"))
    .replace(/[-+]?\d+[.,]\d{2}(?!\d)/g, ` ${AMOUNT} `)
    .split(/[\s.:;,\/#()\[\]<>{}"'`=*•|]+/)
    .filter((word) => word !== "" && word !== "-");
}

const PAY_WORD =
  /^(?:card(?:ul|ului)?|visa|master|mastercard|mc|maestro|amex|american|express|debit|credit|pl[aă]t[aă]|payment|contactless|pay|pan)$/;
// A line that opens with one of these is about the card, whatever follows.
const PAY_OPENER =
  /^(?:card(?:ul|ului)?|visa|master|mastercard|mc|amex|debit|credit)$/;
const PAY_FILLER =
  /^(?:nr|no|num[aă]r|tip|cu|de|bancar|electron|apple|google|samsung|garmin|pos|aprobat[aă]?|suma|total|lei|ron|eur)$/;
const DIGITS = /^\d+$/;

/**
 * A card-terminal line with last digits and no mask: "PLATA CARD VISA 1234",
 * "VISA CLASSIC 1234", "CARD NR.1234", "PAN: 1234", "1234 VISA". Either the
 * line is made only of payment words, numbers and amounts, or it opens with a
 * card word and has no product size on it. "SALAM VISA 1234", "PAN CARRE 500G
 * 1234" and "APA PLATA DORNA 2L 1234" are neither.
 */
function isTerminalLine(words: string[]): boolean {
  const lastDigits = words.some((word, i) =>
    /^\d{4,}$/.test(word) && !UNIT_WORD.test(words[i + 1] ?? "")
  );
  if (!lastDigits || !words.some((word) => PAY_WORD.test(word))) return false;
  const onlyPayment = words.every((word) =>
    PAY_WORD.test(word) || PAY_FILLER.test(word) || DIGITS.test(word) ||
    word === AMOUNT
  );
  if (onlyPayment) return true;
  const opener = words.find((word) => !PAY_FILLER.test(word)) ?? "";
  const hasSize = words.some((word, i) =>
    SIZE.test(word) || (DIGITS.test(word) && UNIT_WORD.test(words[i + 1] ?? ""))
  );
  return PAY_OPENER.test(opener) && !hasSize;
}

const SHOP_WORD =
  /^(?:kaufland|lidl|mega|image|carrefour|auchan|profi|penny|cora|selgros|metro)$/;
const LOYALTY_LABEL =
  /^(?:card(?:ul|ului)?|client(?:ul|ului)?|customer|fidel[a-z]*|loial[a-z]*|loyal[a-z]*|membr[a-z]*|member|(?:my)?club[a-z]*|clubcard|connect|xtra|plus)$/;
const LOYALTY_FILLER =
  /^(?:nr|no|num[aă]r|cod|id|de|al|a|cu|act|for|good|puncte|points)$/;

/**
 * A loyalty or customer line: "Card client: 9876 5432 1098", "KAUFLAND CARD
 * XTRA 2700012345678", "CLIENT NR.12345678", "Lidl Plus ID AB12CD34EF". It
 * has a loyalty label, an ID, and nothing else but shop and label words. A
 * product word anywhere ("CARREFOUR BIO OUA … 5941355000688", "ARIEL XTRA
 * 40SPAL") makes it a product line.
 */
function isLoyaltyLine(words: string[]): boolean {
  // "Carrefour Act for Good" is a programme with no label word in it.
  let label = words.join(" ").includes("act for good");
  let digits = 0;
  let mixedId = false;
  for (const word of words) {
    if (word === AMOUNT || SHOP_WORD.test(word) || LOYALTY_FILLER.test(word)) {
      continue;
    }
    if (LOYALTY_LABEL.test(word)) {
      label = true;
    } else if (/\d/.test(word) && /^[a-z0-9\-_]+$/.test(word)) {
      const count = word.replace(/\D/g, "").length;
      digits += count;
      if (!DIGITS.test(word) && count >= 2 && word.length >= 4) mixedId = true;
    } else {
      return false;
    }
  }
  return label && (digits >= 6 || mixedId);
}

export type FreeTextField = "chain" | "branch" | "label" | "name";

// What a removed number leaves behind: "tel", "nr.", "ID".
const DANGLING =
  /[\s,;:.\-#\/(<'"]*(?<![a-z])(?:tel(?:efon)?|mobil|fax|e-?mail|nr|no|id|cod|num[aă]r)?[\s,;:.\-#\/(<'"]*$/i;

/**
 * For the free-text fields receipt-parse still returns, none of which holds a
 * number of its own: removes names after a staff label, emails, IBANs, card
 * numbers and masks, phone numbers in any grouping, and ID-like numbers and
 * letter-and-digit codes, whatever punctuation joins them. A branch keeps its
 * street numbers and postcode. May return an empty string.
 */
export function scrubFreeText(text: string, field: FreeTextField): string {
  let out = text;
  for (const pattern of STAFF) out = out.replace(pattern, " ");
  for (const { pattern, take } of SHAPES) {
    out = out.replace(pattern, (match) => {
      const taken = take ? take(match) : match;
      return taken === null ? match : " " + match.slice(taken.length);
    });
  }
  // Digit groups joined by spaces, dots, slashes, hyphens or brackets.
  out = out.replace(
    /(?<![A-Za-z0-9])\+?\(?\d+(?:[ .\/\-()]{1,2}\d+)*(?![A-Za-z0-9])/g,
    (match) => scrubDigitGroups(match, field),
  );
  // Letter-and-digit codes, also in parts: "AB12CD34EF", "AB12/CD34".
  out = out.replace(
    /(?<![A-Za-z0-9])[A-Za-z0-9]+(?:[\/\-][A-Za-z0-9]+)*(?![A-Za-z0-9])/g,
    (match) => isCode(match, field) ? " " : match,
  );
  out = out.replace(/\s+/g, " ").replace(/[<('"]\s*[>)'"]/g, " ");
  for (let before = ""; before !== out;) {
    before = out;
    out = out.replace(DANGLING, "").trim();
  }
  return out.replace(/^[\s,;:.\-#\/]+/, "");
}

const DATE = /^\d{1,4}[.\/\-]\d{1,2}[.\/\-]\d{1,4}$/;

function scrubDigitGroups(match: string, field: FreeTextField): string {
  if (DATE.test(match)) return match;
  const count = (part: string) => part.replace(/\D/g, "").length;
  const total = count(match);
  // Unbroken or punctuation-joined: an ID from 6 digits; a postcode has 6.
  const longRun = field === "branch" ? 7 : 6;
  if (!match.includes(" ")) return total >= longRun ? " " : match;
  const phone = /^(?:\+|\(?0)/.test(match) && total >= 9 && total <= 13;
  const parts = match.split(" ");
  const grouped = field === "branch"
    // "Str. Fabricii 12 400632" is a street number and a postcode.
    ? parts.length >= 3 && total >= 9
    : total >= 6;
  if (phone || grouped) return " ";
  return parts.map((part) => count(part) >= longRun ? "" : part).join(" ");
}

/** "100TABS", "16ROLE", "125GX4", "6X330ML", "11-16KG": sizes, not codes. */
const SIZE_LIKE = /^(?:\d+x)?\d+(?:[.,\-]\d+)?[a-z%]+(?:x\d+)?$/i;

function isCode(token: string, field: FreeTextField): boolean {
  if (SIZE_LIKE.test(token)) return false;
  const compact = token.replace(/[\/\-]/g, "");
  const digits = compact.replace(/\D/g, "").length;
  if (digits === compact.length || digits === 0) return false;
  // An address has short codes of its own: "Bl.A12", "DN1-km12".
  return field === "branch"
    ? compact.length >= 8 && digits >= 4
    : compact.length >= 6 && digits >= 2;
}

/** 15 to 19 digits that pass the Luhn checksum every payment card has. */
function isCardNumber(text: string): boolean {
  const digits = text.replace(/\D/g, "");
  if (digits.length < 15 || digits.length > 19) return false;
  let sum = 0;
  for (let i = 0; i < digits.length; i++) {
    let d = Number(digits[digits.length - 1 - i]);
    if (i % 2 === 1) d = d > 4 ? d * 2 - 9 : d * 2;
    sum += d;
  }
  return sum % 10 === 0;
}

/**
 * The longest leading part of `match` that is a valid IBAN (mod 97), or
 * null. The pattern can run on into a following capital word ("…0000 OK").
 */
function ibanPrefix(match: string): string | null {
  for (let end = match.length; end >= 15; end--) {
    if (end < match.length && match[end] !== " ") continue;
    const candidate = match.slice(0, end);
    if (isIban(candidate)) return candidate;
  }
  return null;
}

function isIban(text: string): boolean {
  const iban = text.replace(/ /g, "");
  if (iban.length < 15 || iban.length > 34) return false;
  let remainder = 0;
  for (const char of iban.slice(4) + iban.slice(0, 4)) {
    const value = char >= "A" ? String(char.charCodeAt(0) - 55) : char;
    for (const digit of value) {
      remainder = (remainder * 10 + Number(digit)) % 97;
    }
  }
  return remainder === 1;
}

const CNP_KEY = [2, 7, 9, 1, 4, 6, 3, 5, 8, 2, 7, 9];
const CNP_SHAPE =
  /^[1-8]\d{2}(?:0[1-9]|1[0-2])(?:0[1-9]|[12]\d|3[01])(?:0[1-9]|[1-3]\d|4[0-6]|5[12])\d{4}$/;

function isCnp(digits: string): boolean {
  if (!CNP_SHAPE.test(digits) || isEan13(digits)) return false;
  const sum = CNP_KEY.reduce((s, k, i) => s + k * Number(digits[i]), 0) % 11;
  return (sum === 10 ? 1 : sum) === Number(digits[12]);
}

function isEan13(digits: string): boolean {
  let sum = 0;
  for (let i = 0; i < 12; i++) sum += Number(digits[i]) * (i % 2 === 0 ? 1 : 3);
  return (10 - (sum % 10)) % 10 === Number(digits[12]);
}
