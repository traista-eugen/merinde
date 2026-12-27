import { assert, assertEquals } from "jsr:@std/assert@^1";
import { nonItemReason, scrubFreeText } from "./personal-data.ts";
import {
  NON_ITEM_LINES,
  PRODUCT_LINES,
  UNPRICED_ONLY_LINES,
} from "./personal-data_cases.ts";

Deno.test("guard: every card, loyalty, staff, contact and summary line from the reviews is not an item", () => {
  for (const [kind, lines] of Object.entries(NON_ITEM_LINES)) {
    assert(lines.length > 0);
    for (const line of lines) assertEquals(nonItemReason(line), kind, line);
  }
});

Deno.test("guard: every product line from the reviews is an item", () => {
  for (const line of PRODUCT_LINES) {
    assertEquals(nonItemReason(line), null, line);
  }
});

Deno.test("guard: the two lists never overlap", () => {
  const products = new Set(PRODUCT_LINES);
  for (const line of Object.values(NON_ITEM_LINES).flat()) {
    assert(!products.has(line), line);
  }
});

Deno.test("guard: the known limit, a non-item line in words no list knows, passes it", () => {
  // These are removed because they have no price (see receipt-parse tests).
  for (const line of UNPRICED_ONLY_LINES) {
    assertEquals(nonItemReason(line), null, line);
  }
});

Deno.test("guard: email, IBAN and national ID shapes make a line a non-item", () => {
  assertEquals(nonItemReason("Trimis la ana.pop@example.com azi"), "email");
  assertEquals(nonItemReason("Cont RO49AAAA1B31007593840000 ok"), "iban");
  assertEquals(nonItemReason("Cont RO49AAAA1B31007593840000 OK"), "iban");
  assertEquals(nonItemReason("RO49 AAAA 1B31 0075 9384 0000 BANCA"), "iban");
  assertEquals(nonItemReason("DE89 3704 0044 0532 0130 00"), "iban");
  // 1800101221144 has a valid CNP control digit and an invalid EAN-13 one.
  assertEquals(nonItemReason("CNP 1800101221144"), "national_id");
  // Right length, wrong control digit; and real barcodes.
  assertEquals(nonItemReason("1800101221145"), null);
  for (const ean of ["5941355000688", "5949084021516", "3560070799817"]) {
    assertEquals(nonItemReason(`LAPTE ${ean}`), null, ean);
  }
});

Deno.test("guard: a multi-line text is a non-item if any of its lines is", () => {
  assertEquals(nonItemReason("LAPTE 1L 5,99\nCARD NR.1234"), "card");
  assertEquals(nonItemReason("LAPTE 1L\n2 x 5,99"), null);
});

Deno.test("free text: a discount label keeps the programme and loses the number", () => {
  const cases: [string, string][] = [
    ["Lidl Plus", "Lidl Plus"],
    ["REDUCERE", "REDUCERE"],
    ["Promo 20% 3+1 gratis", "Promo 20% 3+1 gratis"],
    ["Lidl Plus 123456789", "Lidl Plus"],
    ["Lidl Plus 12.345.678", "Lidl Plus"],
    ["Lidl Plus ID AB12CD34EF", "Lidl Plus"],
    ["LIDL PLUS/2700012345678", "LIDL PLUS"],
    ["Kaufland Card XTRA 2700012345678", "Kaufland Card XTRA"],
    ["Kaufland Card XTRA '2700012345678'", "Kaufland Card XTRA"],
    ["Kaufland Card 2700/0123/4567", "Kaufland Card"],
    ["Card fidelitate <2700012345678>", "Card fidelitate"],
    ["CARD FIDELITATE 123.456.789", "CARD FIDELITATE"],
    ["CLIENT NR.12345678", "CLIENT"],
    ["Mega Image Connect ID:AB12/CD34", "Mega Image Connect"],
    ["Reducere 2700 0123 4567 8", "Reducere"],
    ["Card 9876 5432", "Card"],
    ["Promo ****1234", "Promo"],
    ["2700012345678", ""],
    ["Lidl Plus cod: 12345678", "Lidl Plus"],
    ["Reducere cod", "Reducere cod"],
  ];
  for (const [text, clean] of cases) {
    assertEquals(scrubFreeText(text, "label"), clean, text);
  }
});

Deno.test("free text: a product name keeps sizes and loses numbers, emails and codes", () => {
  const cases: [string, string][] = [
    ["Coca-Cola 6x330ml", "Coca-Cola 6x330ml"],
    ["Pampers Mega Box NR5 11-16KG", "Pampers Mega Box NR5 11-16KG"],
    ["Finish Mega Pack 100TABS", "Finish Mega Pack 100TABS"],
    ["Iaurt 125GX4", "Iaurt 125GX4"],
    ["Apă plată Dorna 2L", "Apă plată Dorna 2L"],
    ["Lapte client 12.345.678", "Lapte client"],
    ["Smântână ana.pop@example.com", "Smântână"],
    ["Smântână 9134001234567", "Smântână"],
    ["Ouă AB12CD34EF", "Ouă"],
    ["Paine Casier Ana", "Paine"],
    ["Tort servit de casa", "Tort servit de casa"],
    ["Lapte nr. 12.345.678 bio", "Lapte bio"],
    // Round 4: a label word is only removed with the number after it, and a
    // name keeps its year, size and short codes.
    ["Ficat de cod", "Ficat de cod"],
    ["File de cod", "File de cod"],
    ["Atlantic cod", "Atlantic cod"],
    ["Husă telefon", "Husă telefon"],
    ["Ulei Mobil", "Ulei Mobil"],
    ["Cod", "Cod"],
    ["Telefon mobil", "Telefon mobil"],
    ["Mobil", "Mobil"],
    ["Vin Fetească Neagră 2021 750 ml", "Vin Fetească Neagră 2021 750 ml"],
    ["Test rapid COVID-19", "Test rapid COVID-19"],
    ["Baterii Varta CR2032", "Baterii Varta CR2032"],
    ["Omega-3-6-9", "Omega-3-6-9"],
    ["Faina 000 650 1kg", "Faina 000 650 1kg"],
  ];
  for (const [text, clean] of cases) {
    assertEquals(scrubFreeText(text, "name"), clean, text);
  }
});

Deno.test("free text: a shop chain loses phone numbers and IDs", () => {
  assertEquals(scrubFreeText("Mega Image", "chain"), "Mega Image");
  assertEquals(scrubFreeText("Lidl 0721.23.45.67", "chain"), "Lidl");
  assertEquals(scrubFreeText("Kaufland 2700012345678", "chain"), "Kaufland");
  assertEquals(scrubFreeText("Lidl Casier Ana", "chain"), "Lidl");
});

Deno.test("free text: a branch keeps its address and postcode, and loses phones, IDs and names", () => {
  const kept = [
    "Calea Moșilor",
    "Kaufland Cluj Str. Fabricii 12 400632",
    "Mega Image Bd. Unirii 45, 030823 Bucuresti",
    "Bl.A12 Sc.B DN1-km12",
    "Str. 1 Decembrie 1918 nr. 33",
  ];
  for (const text of kept) assertEquals(scrubFreeText(text, "branch"), text);
  const cases: [string, string][] = [
    ["Dorobanți, tel 0721 234 567", "Dorobanți"],
    ["tel 0721 234 567 Dorobanți", "Dorobanți"],
    ["Cluj Mărăști, Tel 0721 23 45 67", "Cluj Mărăști"],
    ["Titan 0721.23.45.67", "Titan"],
    ["Titan 0721/234567", "Titan"],
    ["Titan (0721) 234 567", "Titan"],
    ["Titan +40 721 23 45 67", "Titan"],
    ["Titan 021 123 4567", "Titan"],
    ["Militari 5941355000688", "Militari"],
    ["Militari, card Lidl Plus LP77AB12CD", "Militari, card Lidl Plus"],
    ["Pipera, Casier: Ana Pop", "Pipera"],
    ["Calea Mosilor, operator Ana Pop", "Calea Mosilor"],
    ["Calea Mosilor 12, servit de Ana", "Calea Mosilor 12"],
    ["Obor **** 1234", "Obor"],
    ["Obor RO49AAAA1B31007593840000", "Obor"],
  ];
  for (const [text, clean] of cases) {
    assertEquals(scrubFreeText(text, "branch"), clean, text);
  }
});
