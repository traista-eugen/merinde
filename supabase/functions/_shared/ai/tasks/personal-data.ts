// Strips personal data from text the model read off a receipt. The prompt
// already forbids it; this is the second line of defence, because a receipt
// photo carries card digits, loyalty numbers and names (issue #16, decision
// 0005). Anything matched is removed, never masked, so nothing recoverable is
// left in a stored line.

export type PersonalDataKind =
  | "card"
  | "iban"
  | "email"
  | "phone"
  | "national_id"
  | "loyalty"
  | "staff";

interface Pattern {
  kind: PersonalDataKind;
  pattern: RegExp;
  /** For patterns that over-match: confirm before removing. */
  accept?: (match: string) => boolean;
}

// A loyalty or customer ID after its label: 6 or more digits, in groups; or
// any token of 6 or more letters, digits and hyphens with at least 2 digits
// ("AB12CD34EF", "LP-48A7-22X9").
const ID = String
  .raw`(?:\d(?:[ \-]?\d){5,}|(?=[A-Z0-9\-]*\d[A-Z0-9\-]*\d)[A-Z0-9](?:-?[A-Z0-9]){5,})(?![A-Z0-9])`;

const SHOP = String
  .raw`(?:kaufland|lidl(?:\s+plus)?|mega(?:\s+image)?|carrefour|auchan|profi|penny|cora|selgros|metro)`;

// Words that make the digits after them a payment card's: "PLATA CARD VISA
// 1234", "Mastercard ...1234", "CARD: 1234".
const PAY = String
  .raw`(?:card(?:ul)?|visa|master\s?card|maestro|amex|american\s+express|pl[aă]t[aă]|payment|contactless)`;
const PAY_FILL = String
  .raw`(?:[\s:\-#/()]|nr\.?|no\.?|debit|credit|bancar|electron|${PAY})*`;

// Order matters: the label patterns consume what follows them first.
const PATTERNS: Pattern[] = [
  {
    // "Casier: Ioana P." / "Operator 12": the rest of the line is a name.
    kind: "staff",
    pattern:
      /\b(?:casier(?:a)?|cashier|operator|v[aâ]nz[aă]tor(?:oare)?)\b\s*[:.\-]?.*$/gim,
  },
  {
    // "Bon emis de Ioana Popescu", "Ati fost servit de Dan", "Served by Ana".
    kind: "staff",
    pattern:
      /\b(?:emis|eliberat|[iî]ntocmit|operat|(?:de)?servi[tț][aăie]?)\s+de(?![a-z]).*$|\b(?:served|issued)\s+by(?![a-z]).*$/gim,
  },
  {
    // "Card client: 9876 5432", "Mega Card 0012345678", "Lidl Plus 123456789",
    // "Lidl Plus ID AB12CD34EF", "Card Kaufland K7F3X91Q2".
    kind: "loyalty",
    pattern: new RegExp(
      String
        .raw`\b(?:card(?:ul)?(?:\s+(?:de\s+)?(?:client|fidelitate|fidel|loialitate|loyalty|${SHOP}))?|client\s+fidel|cod\s+client|${SHOP}\s+card|lidl\s+plus|clubcard|loyalty|fidelitate|nr\.?\s*card)\b(?:\s*(?:nr\.?|no\.?|id|cod|client|membru|member|num[aă]r|#|:|-))*\s*${ID}`,
      "gi",
    ),
  },
  {
    kind: "staff",
    pattern:
      /\b(?:client|customer|nume|name|titular|cump[aă]r[aă]tor)\s*:.*$/gim,
  },
  { kind: "email", pattern: /[\w.+-]+@[\w-]+(?:\.[\w-]+)+/g },
  {
    kind: "iban",
    pattern:
      /(?<![A-Za-z0-9])[A-Z]{2}\d{2}(?: ?[A-Z0-9]{4}){3,7}(?: ?[A-Z0-9]{1,4})?(?![A-Za-z0-9])/g,
  },
  {
    // 4-4-4-4 groups: "4111 1111 1111 1111", "**** **** **** 1234". With a
    // mask it is a card; all digits must pass the card checksum, or a product
    // line such as "OUA M 10BUC 2026 1028 1200 5" would be taken for one.
    kind: "card",
    pattern:
      /(?<![\w*#•])(?:[0-9Xx*#•]{4}[ -]){2,3}[0-9Xx*#•]{1,4}(?![\w*#•])/g,
    accept: (match) => /[^\d -]/.test(match) || isCardNumber(match),
  },
  {
    // Amex: 4-6-5.
    kind: "card",
    pattern: /(?<!\d)\d{4}[ -]\d{6}[ -]\d{5}(?!\d)/g,
    accept: isCardNumber,
  },
  {
    // "************1111", "411111******1111", "XXXXXXXXXXXX1111", "**** 1234".
    kind: "card",
    pattern:
      /(?<![\w])(?:\d{4,6})?(?:[*#•]{4,}|X{4,})(?:[ -]?\d{1,4}(?![\w.,]))?(?!\w)/g,
  },
  {
    // A bare 15 to 19 digit run. 13 and 14 digits are left alone: those are
    // EAN-13 and GTIN-14 product barcodes, which are not personal.
    kind: "card",
    pattern: /(?<!\d)\d{15,19}(?!\d)/g,
  },
  {
    // Digits after a payment word, masked or not: "PLATA CARD VISA 1234",
    // "Mastercard ...1234", "CARD: 1234". An amount ("CARD 49,98") or a size
    // ("MAESTRO 1000 G") is not a card number.
    kind: "card",
    pattern: new RegExp(
      String
        .raw`\b${PAY}(?![a-zăâîșț])${PAY_FILL}(?:\.{2,}\s?)?[\d*#•x]+(?:[ \-][\d*#•x]+)*(?![\w*#•])(?![.,]\d)(?!\s?(?:g|kg|ml|l|cl|buc|x)\b)`,
      "gi",
    ),
    accept: isPaymentTail,
  },
  {
    kind: "phone",
    pattern:
      /(?<![\d+])(?:(?:\+|00)40[ .-]?|0)7\d{2}[ .-]?\d{3}[ .-]?\d{3}(?!\d)/g,
  },
  {
    kind: "phone",
    pattern: /(?<![\d+])0[23]\d{1,2}[ .-]?\d{3}[ .-]?\d{3,4}(?!\d)/g,
  },
  {
    kind: "phone",
    pattern: /(?<![\w+])\+\d{1,3}[ .-]?\d{2,4}[ .-]?\d{3}[ .-]?\d{3,4}(?!\d)/g,
  },
  {
    // Romanian personal ID (CNP); also a 13-digit run, so check its structure
    // and control digit, and leave genuine EAN-13 barcodes alone.
    kind: "national_id",
    pattern: /(?<!\d)\d{13}(?!\d)/g,
    accept: isCnp,
  },
];

export interface ScrubResult {
  text: string;
  /** What was removed, so a caller can drop a line that is about a person. */
  found: PersonalDataKind[];
}

/** Removes personal data from `text` and tidies the spaces it leaves. */
export function scrubPersonalData(text: string): ScrubResult {
  const found = new Set<PersonalDataKind>();
  let out = text;
  for (const { kind, pattern, accept } of PATTERNS) {
    out = out.replace(pattern, (match) => {
      if (accept && !accept(match)) return match;
      found.add(kind);
      return " ";
    });
  }
  return { text: out.replace(/\s+/g, " ").trim(), found: [...found] };
}

/** 13 to 19 digits that pass the Luhn checksum every payment card has. */
function isCardNumber(text: string): boolean {
  const digits = text.replace(/\D/g, "");
  if (digits.length < 13 || digits.length > 19) return false;
  let sum = 0;
  for (let i = 0; i < digits.length; i++) {
    let d = Number(digits[digits.length - 1 - i]);
    if (i % 2 === 1) d = d > 4 ? d * 2 - 9 : d * 2;
    sum += d;
  }
  return sum % 10 === 0;
}

const PAY_PREFIX = new RegExp(`^${PAY}${PAY_FILL}`, "i");

/**
 * What follows the payment words is card digits: 4 or more digits and mask
 * characters ("1234", "**34"), or 2 or more digits after dots ("...34").
 */
function isPaymentTail(match: string): boolean {
  const tail = match.replace(PAY_PREFIX, "");
  const marks = tail.replace(/[^\d*#•x]/gi, "").length;
  return marks >= 4 || (tail.startsWith("..") && /\d{2}/.test(tail));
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
