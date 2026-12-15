import { assertEquals } from "jsr:@std/assert@^1";
import { aliasKey } from "./alias.ts";

Deno.test("aliasKey: prices, quantities and VAT letters are not part of the key", () => {
  assertEquals(aliasKey("GARL 250G"), "garl 250g");
  assertEquals(aliasKey("GARL 250G 2 x 5,49 10,98 B"), "garl 250g");
  assertEquals(aliasKey("GARL 250G 1 x 5,49 5,49 B"), "garl 250g");
});

Deno.test("aliasKey: lowercase, no diacritics, one space between words", () => {
  assertEquals(aliasKey("  Brânză   TELEMEA  200g "), "branza telemea 200g");
  assertEquals(aliasKey("Ouă M-10 buc."), "oua buc");
});

Deno.test("aliasKey: codes and barcodes are left out", () => {
  assertEquals(aliasKey("5941234567890 LAPTE 1.5% 1L"), "lapte 1l");
  assertEquals(aliasKey("LAPTE AB12CD34EF 1L"), "lapte 1l");
});

Deno.test("aliasKey: nothing to learn from a line without a product name", () => {
  assertEquals(aliasKey("12,50"), null);
  assertEquals(aliasKey("2 x 5,49 B"), null);
  assertEquals(aliasKey("AB"), null);
});

Deno.test("aliasKey: card, loyalty and contact lines never become aliases", () => {
  assertEquals(aliasKey("CARD VISA **** 4242"), null);
  assertEquals(aliasKey("Card Lidl Plus 1234567890123"), null);
  assertEquals(aliasKey("Tel: 0723 456 789"), null);
});

Deno.test("aliasKey: brand words that look like card words still count on a product", () => {
  assertEquals(aliasKey("APA PLATA 2L"), "apa plata 2l");
  assertEquals(aliasKey("SALAM VISA 300G"), "salam visa 300g");
});

Deno.test("aliasKey: a very long text isn't a product name", () => {
  assertEquals(aliasKey("PRODUS ".repeat(20)), null);
});
