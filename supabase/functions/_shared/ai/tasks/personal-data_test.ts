import { assertEquals } from "jsr:@std/assert@^1";
import { scrubPersonalData } from "./personal-data.ts";

function scrub(text: string) {
  return scrubPersonalData(text);
}

Deno.test("card numbers: masked, grouped, plain and Amex forms are removed", () => {
  for (
    const card of [
      "4111 1111 1111 1111",
      "4111-1111-1111-1111",
      "**** **** **** 1234",
      "************1111",
      "411111******1111",
      "XXXXXXXXXXXX1111",
      "4111111111111111",
      "3782 822463 10005",
    ]
  ) {
    const result = scrub(`PLATA ${card} 49,98`);
    assertEquals(result.text, "PLATA 49,98", card);
    assertEquals(result.found, ["card"], card);
  }
});

Deno.test("card numbers: a labelled card line loses every digit of the number", () => {
  const result = scrub("CARD 4111 1111 1111 1111 49,98");
  assertEquals(/\d{4}/.test(result.text), false, result.text);
  assertEquals(result.found.length > 0, true);
});

Deno.test("card numbers: the last digits after a payment word are removed, masked or not", () => {
  for (
    const line of [
      // The reviewer's three, then Romanian card-terminal slips.
      "PLATA CARD VISA 1234",
      "Mastercard ...1234",
      "CARD: 1234",
      "PLATĂ CARD: 1234",
      "Nr. card: 1234",
      "CARD BANCAR ....1234",
      "VISA CONTACTLESS **** 1234",
      "PLATA CARD MASTERCARD DEBIT xxxx5678",
      "Maestro **34",
      "CARDUL NR 9012",
      "VISA ELECTRON 4321 APROBAT",
      // A mistyped full number fails the checksum; the payment word still takes it.
      "VISA 4111 1111 1111 1112",
    ]
  ) {
    const result = scrub(line);
    assertEquals(result.found, ["card"], line);
    assertEquals(/\d/.test(result.text), false, `${line} -> ${result.text}`);
  }
  // The amount on a payment line is not a card number and stays.
  assertEquals(scrub("CARD VISA 1234 49,98"), {
    text: "49,98",
    found: ["card"],
  });
});

Deno.test("card numbers: amounts, sizes and discounts after a payment word are kept", () => {
  for (
    const line of [
      "PLATA CARD 49,98",
      "CARD 49.98",
      "CARD 1249,98",
      "TOTAL PLATA 149,98",
      "PLATA NUMERAR 50,00",
      "REDUCERE CARD -2,00",
      "CARD CADOU 100",
      "CAFEA MAESTRO 1000G",
      "CAFEA MAESTRO 1000 G",
    ]
  ) {
    assertEquals(scrub(line), { text: line, found: [] }, line);
  }
});

Deno.test("card numbers: unmasked digit groups that fail the card checksum are not a card", () => {
  for (
    const line of [
      "OUA M 10BUC 2026 1028 1200 5",
      "LOT 2026 1028 1200 0001",
      "BON 0012 0034 0056",
    ]
  ) {
    assertEquals(scrub(line), { text: line, found: [] }, line);
  }
  // A real number passes it, with or without separators, also 4-6-5.
  for (
    const card of [
      "5555 5555 5555 4444",
      "4111-1111-1111-1111",
      "3782 822463 10005",
    ]
  ) {
    assertEquals(scrub(`X ${card}`), { text: "X", found: ["card"] }, card);
  }
  // 4-6-5 digits that aren't a card stay.
  assertEquals(scrub("3782 822463 10006").found, []);
});

Deno.test("iban, email and phone numbers are removed", () => {
  assertEquals(scrub("Cont RO49AAAA1B31007593840000 ok").text, "Cont ok");
  assertEquals(scrub("Cont RO49 AAAA 1B31 0075 9384 0000").found, ["iban"]);
  assertEquals(
    scrub("Trimis la ana.pop@example.com azi").text,
    "Trimis la azi",
  );
  for (
    const phone of [
      "0721 234 567",
      "0721234567",
      "+40 721 234 567",
      "0040721234567",
      "021 123 4567",
    ]
  ) {
    assertEquals(scrub(`Tel ${phone} gata`).text, "Tel gata", phone);
    assertEquals(scrub(`Tel ${phone} gata`).found, ["phone"], phone);
  }
});

Deno.test("national id: a valid CNP is removed, an EAN-13 barcode is not", () => {
  // 1800101221144 has a valid CNP control digit and an invalid EAN-13 one.
  assertEquals(scrub("CNP 1800101221144 client").text, "CNP client");
  assertEquals(scrub("CNP 1800101221144 client").found, ["national_id"]);
  for (const ean of ["5941355000688", "5949084021516", "3560070799817"]) {
    assertEquals(scrub(`LAPTE ${ean}`), { text: `LAPTE ${ean}`, found: [] });
  }
  // Right length, wrong control digit: not a CNP.
  assertEquals(scrub("1800101221145").found, []);
});

Deno.test("loyalty ids are removed with their label, program names stay", () => {
  assertEquals(scrub("Card client: 9876 5432 1098").found, ["loyalty"]);
  assertEquals(scrub("Card client: 9876 5432 1098").text, "");
  assertEquals(scrub("Mega Card 0012345678 puncte 4").text, "puncte 4");
  assertEquals(scrub("Lidl Plus 123456789").text, "");
  assertEquals(scrub("KAUFLAND CARD nr. 7001 2345 6789").found, ["loyalty"]);
  // Letters and digits mixed: any token of 6+ characters with 2+ digits.
  for (
    const line of [
      "Lidl Plus ID AB12CD34EF",
      "Lidl Plus: ab12cd34ef",
      "CARD FIDELITATE: MG12345678",
      "Card de fidelitate nr. K7F3X91Q2",
      "Card Kaufland K7F3X91Q2",
      "Mega Card nr MI-0042-7719",
      "Card client cod A1B2C3",
      "CLUBCARD 63400X1234Z",
      "Număr card Carrefour: CRF9981A22",
    ]
  ) {
    const result = scrub(line);
    assertEquals(result.found, ["loyalty"], line);
    assertEquals(/\d/.test(result.text), false, `${line} -> ${result.text}`);
  }
  assertEquals(scrub("Cod client Lidl Plus: LP-48A7-22X9 puncte 12"), {
    text: "Cod client puncte 12",
    found: ["loyalty"],
  });
  // A discount line names the program but carries no ID.
  for (
    const line of [
      "LIDL PLUS REDUCERE -3,00",
      "Kaufland Card -1,50",
      "REDUCERE CARD -2,00",
      "CARD CADOU 100",
      "Lidl Plus cupon 2LEI",
      "REDUCERE CARD KAUFLAND -10%",
      "CARD CADOU 100LEI",
    ]
  ) {
    assertEquals(scrub(line), { text: line, found: [] }, line);
  }
});

Deno.test("staff and customer names are removed from the label to the end of the line", () => {
  assertEquals(scrub("Casier: Ioana Popescu"), { text: "", found: ["staff"] });
  assertEquals(scrub("CASIERA 03 Maria Ionescu").found, ["staff"]);
  assertEquals(scrub("Operator: 12").text, "");
  assertEquals(scrub("Client: Ion Vasilescu").found, ["staff"]);
  assertEquals(scrub("Vânzător: Dan").text, "");
  // Without a label, after the usual phrasings.
  assertEquals(scrub("Bon emis de Ioana Popescu"), {
    text: "Bon",
    found: ["staff"],
  });
  for (
    const line of [
      "Ati fost servit de Dan",
      "Ați fost serviți de: Maria I.",
      "Deservit de Ana",
      "Served by John",
    ]
  ) {
    assertEquals(scrub(line).found, ["staff"], line);
    assertEquals(/Dan|Maria|Ana|John/.test(scrub(line).text), false, line);
  }
  assertEquals(
    scrub("TOTAL 12,50\nCasier: Ana B.\nMULTUMIM").text,
    "TOTAL 12,50 MULTUMIM",
  );
});

Deno.test("ordinary receipt text is left untouched", () => {
  for (
    const line of [
      "LAPTE 3.5% 1L",
      "2 x 5,49 = 10,98",
      "BANANE 1,215 KG x 6,99",
      "GARL 250G 4,99 B",
      "TVA B 9% 1,23",
      "SACOSA BIO 0,45",
      "GARANTIE SGR 0,50",
      "Pret client 5,99",
      "13:45 28-10-2026",
    ]
  ) {
    assertEquals(scrub(line), { text: line, found: [] }, line);
  }
});
