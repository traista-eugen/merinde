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

/** Why a line the model returned as an item is not kept as one. */
export type NonItemReason = PersonalDataKind | "summary";

const LETTER = "a-zăâîșşțţ";
const STAFF_WORD = String
  .raw`(?:casier(?:a|ă|ul|ului|i[tțţ](?:a|ă|ei))?|cashier|operato(?:r|rul|are|area)|v[aâ]nz[aă]to(?:r|are)(?:ul|ea)?|lucr[aă]to(?:r|are)(?:\s+comercial[aă]?)?)`;
const EMAIL = /[\w.+-]+@[\w-]+(?:\.[\w-]+)+/g;

// Staff and customer labels: the rest of the line is a name.
const STAFF: RegExp[] = [
  // "Casier: Ioana P.", "CASIERITEI ANA", "Operatoare: Ana", "Operator 12",
  // "Vânzătoare: Elena", "VANZ: ION", "LUCRATOR COMERCIAL: ANA", "OP: Maria".
  // The word opens the line, has a colon, or a name follows it, perhaps
  // after a number ("CASA 02 CASIER ANA POPESCU", "POS 2 OPERATOR 14 ION").
  // "JOC OPERATOR 49,99" and "DETERGENT OP. 2L" are products.
  new RegExp(
    String
      .raw`(?:^\s*${STAFF_WORD}(?![${LETTER}0-9])|(?<![${LETTER}0-9])${STAFF_WORD}(?:\s*:|[\s.\-]+(?:\d+\s+)?[${LETTER}]{2,})|^\s*(?:op|v[aâ]nz)\s*[:.]).*$`,
    "gim",
  ),
  // "Bon emis de Ioana Popescu", "Ati fost servit de Dan", "Servit: Dan",
  // "V-a servit: Ana", "Served by Ana". A bare "servit de" counts only at
  // the start of the line: "TORT SERVIT DE CASA 500G" is a product.
  /\b(?:emis|eliberat|[iî]ntocmit|operat)\s+de(?![a-z]).*$|\ba[tț]i\s+fost\s+(?:de)?servi[tț][aăie]?(?![a-z]).*$|^\s*(?:de)?servi[tț][aăie]?\s*(?:de(?![a-z])|:).*$|\bv-?\s?a\s+servit(?![a-z]).*$|\b(?:served|issued)\s+by(?![a-z]).*$/gim,
  // "Posesor card: POPESCU ION", "Detinator card POPESCU ION".
  /(?<![a-z])(?:posesor|de[tțţ]in[aă]tor)(?:ul)?(?:\s+(?:de\s+)?card(?:ul|ului)?)?(?![a-z]).*$/gim,
  /\b(?:client|customer|nume|name|titular|cump[aă]r[aă]tor)\s*:.*$/gim,
  // "Client Popescu Ion", "Client fidel Popescu Ion": a line that opens with
  // the customer, no colon. "Client fidel -2,00" has no name.
  new RegExp(
    String
      .raw`^\s*(?:client|customer|cump[aă]r[aă]tor)(?:ul)?\s+(?:fidel\s+)?(?!(?:fidel|card|nr|cod|id)(?![${LETTER}]))[${LETTER}]{2,}.*$`,
    "gim",
  ),
];

// A shop's name or address has no "servit de" of its own, so there it counts
// anywhere.
const SERVED_BY = /\b(?:de)?servi[tț][aăie]?\s+de(?![a-z]).*$/gim;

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
    // A mask of 2 or more characters and the digits it leaves: glued
    // ("************1111", "411111******1111", "**34", "xxxx5678", "...1234")
    // or the last four after a space ("**** 1234"). A single star, a mask
    // before a size or a 3-digit number is product text: "2 BUC * 250 G",
    // "LAPTE 1L *1234", "PIZZA ** 450".
    kind: "card",
    pattern:
      /(?<![\w*#•.])(?:\d{4,6})?(?:[*•]{2,}|#{2,}|x{2,}|\.{2,})[*#•x]*(?:\d{2,4}|[ -]\d{4})(?![\w*#•]|[.,]\d|\s?(?:g|gr|kg|ml|l|cl|buc)(?![a-z]))/gi,
  },
  {
    // A long mask with no digits left at all.
    kind: "card",
    pattern: /(?<![\w*#•])(?:[*#•]{6,}|X{8,})(?![\w*#•])/g,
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
// The label alone is a product word ("HUSA TELEFON 6.1", "MOBIL 1 5W30"),
// so a phone-length number, 9 or more digits, must follow it.
const LABELLED_PHONE =
  /(?<![a-z])(?:tel(?:efon)?|mobil|fax)(?![a-z])[\s.:]*[+(]?\d(?:[ .\-\/()]{0,2}\d){8,}|(?<![\d+])(?:\+|00)40(?:[ .\-\/()]{0,2}\d){9}(?!\d)/i;
const CONTACT_LINE = /^\s*(?:e-?mail|www)(?![a-z])/i;

/**
 * Why a line the model returned as an item is not one: it carries personal
 * data in a shape of its own, or it is a staff, customer, contact,
 * card-terminal or loyalty line. Null for a product line. Brand words on a
 * product line ("APA PLATA", "MEGA PACK", "SALAM VISA") never count.
 */
export function nonItemReason(text: string): NonItemReason | null {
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
  if (text.split("\n").some((line) => isSummaryLine(lineWords(line)))) {
    return "summary";
  }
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
    // "49,98 LEI" and "19,00%" are amounts, not sizes.
    .replace(
      /[-+]?\d+[.,]\d{2}\s?(?:lei|ron|eur|euro|%)(?![a-z0-9])/g,
      ` ${AMOUNT} `,
    )
    .replace(/\d+[.,]\d+(?=\s?[a-z%])/g, (size) => size.replace(/[.,]/, "_"))
    .replace(/[-+]?\d+[.,]\d{2}(?!\d)/g, ` ${AMOUNT} `)
    .split(/[\s.:;,\/#()\[\]<>{}"'`=*•|]+/)
    .filter((word) => word !== "" && word !== "-");
}

const PAY_WORD =
  /^(?:card(?:ul|ului)?|visa|master|mastercard|mc|maestro|amex|american|express|debit|credit|pl[aă]t[aă]|payment|contactless|pay|pan|pluxee|edenred|sodexo)$/;
// A line that opens with one of these and has a 4-digit number is about the
// card, whatever follows. "MC" and "MASTER" also open brand names.
const PAY_OPENER = /^(?:card(?:ul|ului)?|visa|mastercard|amex|debit|credit)$/;
const PAY_FILLER =
  /^(?:nr|no|num[aă]r|tip|cu|de|bancar|electron|apple|google|samsung|garmin|pos|aprobat[aă]?|achitat[aă]?|pl[aă]tit[aă]?|tranzac[tț]i[ea]|cashback|tichete?|mas[aă]|suma|total|lei|ron|eur|bt|bcr|brd|ing|cec|raiffeisen|unicredit|revolut)$/;
// Words of a total, payment, change or VAT line.
const SUMMARY_WORD =
  /^(?:total|subtotal|numerar|cash|rest|tva|vat|bon|fiscal|din|care|[a-z]|\d+%)$/;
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
  // Last digits are four; a longer number after a product word is a barcode
  // ("CARD SIM ORANGE 5942321000012").
  const lastFour = words.some((word, i) =>
    /^\d{4}$/.test(word) && !UNIT_WORD.test(words[i + 1] ?? "")
  );
  return PAY_OPENER.test(opener) && lastFour && !hasSize;
}

/**
 * A total, subtotal, payment-method, change or VAT line with no digits of a
 * card on it: "TOTAL 49,98", "PLATA CARD 49,98", "NUMERAR 100,00", "TVA B 9%
 * 1,23". Nothing personal, but not something that was bought.
 */
function isSummaryLine(words: string[]): boolean {
  const isWord = (word: string) =>
    SUMMARY_WORD.test(word) || PAY_WORD.test(word) || PAY_FILLER.test(word);
  return words.some((word) =>
    /^[a-zăâîșşțţ]{2,}$/.test(word) && isWord(word)
  ) &&
    words.every((word) => word === AMOUNT || isWord(word));
}

/** A size as lineWords leaves it: "1000ml", "2_2l", "100m", "6x330ml". */
const WORD_SIZE = /^(?:\d{1,3}x)?\d{1,5}(?:_\d+)?[a-z%]{1,8}(?:x\d+)?$/;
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
  for (const [i, word] of words.entries()) {
    if (word === AMOUNT || SHOP_WORD.test(word) || LOYALTY_FILLER.test(word)) {
      continue;
    }
    // A size is product text, never an ID: "XTRA 1000ML", "CLUB 330ML".
    const next = words[i + 1] ?? "";
    if (WORD_SIZE.test(word) || (DIGITS.test(word) && UNIT_WORD.test(next))) {
      return false;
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

// Marks where something was removed, so the label it leaves behind ("tel",
// "nr.", "ID") goes too, and only there: "Ficat de cod" keeps its cod.
const CUT = "\u0002";
const LABEL_BEFORE_CUT = new RegExp(
  String
    .raw`(?<![a-z])(?:tel(?:efon)?|mobil|fax|e-?mail|nr|no|id|cod|num[aă]r)?[\s,;:.\-#\/(<'"]*${CUT}[\s>)'"${CUT}]*`,
  "gi",
);

/**
 * For the free-text fields receipt-parse still returns, none of which holds a
 * number of its own: removes names after a staff label, emails, IBANs, card
 * numbers and masks, phone numbers in any grouping, and ID-like numbers and
 * letter-and-digit codes, whatever punctuation joins them. A branch keeps its
 * street numbers and postcode. May return an empty string.
 */
export function scrubFreeText(text: string, field: FreeTextField): string {
  let out = text;
  for (const pattern of STAFF) out = out.replace(pattern, CUT);
  if (field === "chain" || field === "branch") {
    out = out.replace(SERVED_BY, CUT);
  }
  for (const { pattern, take } of SHAPES) {
    out = out.replace(pattern, (match) => {
      const taken = take ? take(match) : match;
      return taken === null ? match : CUT + match.slice(taken.length);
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
    (match) => isCode(match, field) ? CUT : match,
  );
  if (!out.includes(CUT)) return out.replace(/\s+/g, " ").trim();
  return out.replace(LABEL_BEFORE_CUT, " ").replace(/\s+/g, " ")
    .replace(/^[\s,;:.\-#\/]+|[\s,;:\-#\/(<]+$/g, "");
}

const STRICT: ReadonlySet<FreeTextField> = new Set(["label", "chain"]);
const DATE = /^\d{1,4}[.\/\-]\d{1,2}[.\/\-]\d{1,4}$/;

function scrubDigitGroups(match: string, field: FreeTextField): string {
  if (DATE.test(match)) return match;
  const count = (part: string) => part.replace(/\D/g, "").length;
  const total = count(match);
  // Unbroken or punctuation-joined: an ID from 6 digits; a postcode has 6.
  const longRun = field === "branch" ? 7 : 6;
  if (!match.includes(" ")) return total >= longRun ? CUT : match;
  const phone = /^(?:\+|\(?0)/.test(match) && total >= 9 && total <= 13;
  const parts = match.split(" ");
  // A label or a chain holds no numbers. A branch has a street number and a
  // postcode ("Str. Fabricii 12 400632"), a name a year and a size ("Vin
  // 2021 750 ml").
  const grouped = STRICT.has(field)
    ? total >= 6
    : parts.length >= 3 && total >= 9;
  if (phone || grouped) return CUT;
  return parts.map((part) => count(part) >= longRun ? CUT : part).join(" ");
}

/** "100TABS", "16ROLE", "125GX4", "6X330ML", "11-16KG": sizes, not codes. */
const SIZE_LIKE = /^(?:\d+x)?\d+(?:[.,\-]\d+)?[a-z%]+(?:x\d+)?$/i;

function isCode(token: string, field: FreeTextField): boolean {
  if (SIZE_LIKE.test(token)) return false;
  const compact = token.replace(/[\/\-]/g, "");
  const digits = compact.replace(/\D/g, "").length;
  if (digits === compact.length || digits === 0) return false;
  // An address and a product name have short codes of their own: "Bl.A12",
  // "DN1-km12", "CR2032", "COVID-19", "Omega-3-6-9".
  return STRICT.has(field)
    ? compact.length >= 6 && digits >= 2
    : compact.length >= 8 && digits >= 4;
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
