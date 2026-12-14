// Strips personal data from text the model read off a receipt. The prompt
// already forbids it; this is the second line of defence, because a receipt
// photo carries card digits, loyalty numbers and names (issue #16, decision
// 0005). Anything matched is removed, never masked, so nothing recoverable is
// left in a stored line.
//
// Card last digits and loyalty IDs have no shape of their own, so they are
// found by context: once a payment or loyalty word is on a line, every later
// token that looks like card digits or an ID is personal, whatever words sit
// in between, unless it is clearly an amount or a product size.

export type PersonalDataKind =
  | "card"
  | "iban"
  | "email"
  | "phone"
  | "national_id"
  | "loyalty"
  | "staff";

/** One pass over the text. Order matters: earlier steps consume first. */
type Step =
  | {
    kind: PersonalDataKind;
    pattern: RegExp;
    /**
     * For patterns that over-match: the leading part of the match to remove,
     * or null to leave it alone. Without it the whole match is removed.
     */
    take?: (match: string) => string | null;
  }
  | {
    kind: PersonalDataKind;
    /** The line without its personal data, or null if it has none. */
    line: (line: string) => string | null;
  };

const whole = (ok: (match: string) => boolean) => (match: string) =>
  ok(match) ? match : null;

// A letter after a word, where `\b` fails on Romanian diacritics.
const NO_LETTER = String.raw`(?![a-zăâîșşțţ0-9])`;
const NO_LETTER_BEFORE = String.raw`(?<![a-zăâîșşțţ0-9])`;
// "Nr. card", "Cod client", "ID client": removed together with the word.
const LABEL_PREFIX = String.raw`(?:(?:nr\.?|num[aă]r|cod|id)\s*)?`;

const SHOP = String
  .raw`(?:kaufland|lidl|mega(?:\s+image)?|carrefour|auchan|profi|penny|cora|selgros|metro)`;

// Words after which digits are a payment card's. "Maestro" is also a brand
// of coffee and wine, so on its own it gets a narrower rule (see cardTokens).
const PAY_STRONG = String
  .raw`(?:card(?:ul)?|visa|master\s?card|amex|american\s+express|pl[aă]t[aă]|payment|contactless|pay|pan)`;
const PAY_TRIGGER = new RegExp(
  `${NO_LETTER_BEFORE}${LABEL_PREFIX}(?:${PAY_STRONG}|maestro)${NO_LETTER}`,
  "i",
);
const PAY_STRONG_WORD = new RegExp(
  `${NO_LETTER_BEFORE}${PAY_STRONG}${NO_LETTER}`,
  "i",
);

// Words after which a long number or a letter-and-digit token is a loyalty
// or customer ID. Shop names count, so a programme this list has never heard
// of ("Kaufland Card XTRA", "Mega Connect", "Auchan MyCLUB") is still covered.
const LOYALTY_TRIGGER = new RegExp(
  `${NO_LETTER_BEFORE}${LABEL_PREFIX}(?:card(?:ul)?|client(?:ul)?|customer|fidel[a-z]*|loial[a-z]*|loyal[a-z]*|membr[a-z]*|member|(?:my)?club[a-z]*|connect|xtra|act\\s+for\\s+good|${SHOP})${NO_LETTER}`,
  "i",
);

const STEPS: Step[] = [
  {
    // "Casier: Ioana P." / "Operator 12" / "OP: Maria": the rest of the line
    // is a name.
    kind: "staff",
    pattern: new RegExp(
      String
        .raw`${NO_LETTER_BEFORE}(?:(?:casier(?:a|ă|ul|i[tțţ][aă])?|cashier|operator(?:ul)?|v[aâ]nz[aă]to(?:r|are)(?:ul|ea)?)${NO_LETTER}|op\s*[:.]).*$`,
      "gim",
    ),
  },
  {
    // "Bon emis de Ioana Popescu", "Ati fost servit de Dan", "V-a servit:
    // Ana", "Served by Ana".
    kind: "staff",
    pattern:
      /\b(?:emis|eliberat|[iî]ntocmit|operat|(?:de)?servi[tț][aăie]?)\s+de(?![a-z]).*$|\bv-?\s?a\s+servit(?![a-z]).*$|\b(?:served|issued)\s+by(?![a-z]).*$/gim,
  },
  { kind: "loyalty", line: scrubLoyaltyLine },
  {
    kind: "staff",
    pattern:
      /\b(?:client|customer|nume|name|titular|cump[aă]r[aă]tor)\s*:.*$/gim,
  },
  {
    // "Client Popescu Ion": a line that opens with the customer, no colon.
    kind: "staff",
    pattern:
      /^\s*(?:client|customer|cump[aă]r[aă]tor)(?:ul)?\s+(?!(?:fidel|card|nr|cod|id)(?![a-z]))[a-zăâîșşțţ]{2,}.*$/gim,
  },
  { kind: "email", pattern: /[\w.+-]+@[\w-]+(?:\.[\w-]+)+/g },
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
    take: whole((match) => /[^\d -]/.test(match) || isCardNumber(match)),
  },
  {
    // Amex: 4-6-5.
    kind: "card",
    pattern: /(?<!\d)\d{4}[ -]\d{6}[ -]\d{5}(?!\d)/g,
    take: whole(isCardNumber),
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
  { kind: "card", line: scrubPaymentLine },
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
    take: whole(isCnp),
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
  for (const step of STEPS) {
    if ("line" in step) {
      out = out.split("\n").map((line) => {
        const clean = step.line(line);
        if (clean === null) return line;
        found.add(step.kind);
        return clean;
      }).join("\n");
      continue;
    }
    out = out.replace(step.pattern, (match) => {
      const taken = step.take ? step.take(match) : match;
      if (taken === null) return match;
      found.add(step.kind);
      return " " + match.slice(taken.length);
    });
  }
  return { text: out.replace(/\s+/g, " ").trim(), found: [...found] };
}

/**
 * For fields that never hold a number of their own (a shop branch, a
 * discount label, a product name): personal data is removed, and so is any
 * run of 6 or more digits, labelled or not.
 */
export function scrubFreeText(text: string): ScrubResult {
  const { text: scrubbed, found } = scrubPersonalData(text);
  return {
    text: scrubbed.replace(/\d(?:[ \-]?\d){5,}/g, " ").replace(/\s+/g, " ")
      .trim(),
    found,
  };
}

interface Token {
  /** The token without the punctuation around it. */
  core: string;
  /** Where it ends in the line. */
  end: number;
}

/**
 * Removes from the trigger word to the last token `pick` marks as personal;
 * null when the line has no trigger or nothing personal follows it.
 */
function scrubAfter(
  line: string,
  trigger: RegExp,
  pick: (tokens: Token[]) => number,
): string | null {
  const match = trigger.exec(line);
  if (!match) return null;
  const start = match.index + match[0].length;
  const tokens: Token[] = [];
  for (const found of line.slice(start).matchAll(/\S+/g)) {
    tokens.push({
      core: found[0].replace(/^[:#(\[\-=]+/, "").replace(/[)\],;:.]+$/, ""),
      end: start + found.index + found[0].length,
    });
  }
  const last = pick(tokens);
  if (last < 0) return null;
  return `${line.slice(0, match.index)} ${line.slice(tokens[last].end)}`;
}

const UNIT = String.raw`(?:g|gr|kg|ml|l|cl|buc|bucati|buc[aă][tț]i|pcs)`;
const CURRENCY = String.raw`(?:lei|ron|eur|euro)`;
/** "1000ML", "0.75L", "6X330ML", "100LEI": a size or an amount, not an ID. */
const SIZE = new RegExp(
  `^(?:\\d+x)?\\d+(?:[.,]\\d+)?(?:${UNIT}|${CURRENCY}|%)$`,
  "i",
);
/** A unit, currency or multiplier standing after a number: "1000 GR". */
const AFTER_NUMBER = new RegExp(`^(?:${UNIT}|${CURRENCY}|x|%)$`, "i");
const DIGITS = /^\d+$/;
/** Masked card digits: "****1234", "xxxx5678", "**34", "411111******1111". */
const MASKED = /^\.*\d{0,6}(?:[*#•]+|x{2,})[\d*#•x]*$/i;
/** Last digits after dots: "...1234", "..34", ".1234". */
const DOTTED = /^(?:\.{2,}\d{2,}|\.\d{3,})$/;

/**
 * "PLATA CARD VISA 1234", "VISA CLASSIC 1234", "APPLE PAY ...1234", "Card
 * .1234": after a payment word, masked digits and any group of 4 or more
 * digits are card digits. Amounts ("CARD 49,98") and sizes ("1000 G") stay.
 */
function scrubPaymentLine(line: string): string | null {
  const strong = PAY_STRONG_WORD.test(line);
  return scrubAfter(line, PAY_TRIGGER, (tokens) => {
    let last = -1;
    tokens.forEach(({ core }, i) => {
      const next = tokens[i + 1]?.core ?? "";
      if (MASKED.test(core) && (/\d/.test(core) || core.length >= 4)) last = i;
      else if (DOTTED.test(core)) last = i;
      else if (/^\d{4,}$/.test(core) && !AFTER_NUMBER.test(next)) {
        // "CAFEA MAESTRO 1000 BOABE", "VIN MAESTRO 2019 0.75L": with no other
        // payment word, a number followed by product text is not a card.
        const productText = /^\p{L}/u.test(next) || SIZE.test(next);
        if (strong || !productText) last = i;
      }
    });
    return last;
  });
}

/**
 * "Card client: 9876 5432", "KAUFLAND CARD XTRA 2700012345678", "Membru
 * 2700012345678", "Lidl Plus ID AB12CD34EF": after a loyalty word, 6 or more
 * digits (in one run or in groups) and any token of 6 or more letters and
 * digits with at least 2 digits are an ID.
 */
function scrubLoyaltyLine(line: string): string | null {
  return scrubAfter(line, LOYALTY_TRIGGER, (tokens) => {
    let last = -1;
    const cores = tokens.map((token) => token.core.replace(/^\.+/, ""));
    for (let i = 0; i < cores.length; i++) {
      const core = cores[i];
      if (DIGITS.test(core)) {
        // "9876 5432 1098": neighbouring digit groups are one number.
        let end = i;
        let digits = 0;
        while (end < cores.length && DIGITS.test(cores[end])) {
          digits += cores[end].length;
          end++;
        }
        if (digits >= 6) last = end - 1;
        i = end - 1;
      } else if (isIdToken(core)) {
        last = i;
      }
    }
    return last;
  });
}

function isIdToken(core: string): boolean {
  if (!/^[a-z0-9](?:-?[a-z0-9]){5,}$/i.test(core)) return false;
  if ((core.match(/\d/g) ?? []).length < 2) return false;
  // Masked card digits are the payment step's; sizes and dates are neither.
  if (/^[\dx]+$/i.test(core) && /x/i.test(core)) return false;
  if (SIZE.test(core)) return false;
  if (/^\d{1,4}-\d{1,2}-\d{1,4}$/.test(core)) return false;
  return true;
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
