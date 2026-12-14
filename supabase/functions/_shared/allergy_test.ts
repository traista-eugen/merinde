import { assertEquals } from "jsr:@std/assert@^1";
import {
  allergensFor,
  allergensInName,
  allergensInStep,
  checkAllergies,
  type Eater,
  findAllergyConflicts,
  findUncheckedAllergies,
} from "./allergy.ts";

Deno.test("keywords: Romanian and English names point to their EU allergen", () => {
  const cases: [string, string[]][] = [
    ["unt", ["milk"]],
    ["Smântână 20%", ["milk"]],
    ["telemea de vacă", ["milk"]],
    ["parmesan", ["milk"]],
    ["lapte pasteurizat", ["milk"]],
    ["ouă", ["eggs"]],
    ["maioneză", ["eggs"]],
    ["nuci", ["nuts"]],
    ["migdale feliate", ["nuts"]],
    ["alune de pădure", ["nuts"]],
    ["alune de pământ", ["peanuts"]],
    ["făină albă", ["gluten"]],
    ["paste penne", ["gluten"]],
    ["foi de plăcintă", ["gluten"]],
    ["sos de soia", ["gluten", "soy"]],
    ["creveți", ["crustaceans"]],
    ["fructe de mare", ["crustaceans", "molluscs"]],
    ["midii", ["molluscs"]],
    ["somon afumat", ["fish"]],
    ["țelină", ["celery"]],
    ["ţelină (cedilla)", ["celery"]],
    ["muștar de Dijon", ["mustard"]],
    ["tahini", ["sesame"]],
    ["vin alb sec", ["sulphites"]],
  ];
  for (const [name, expected] of cases) {
    assertEquals(allergensInName(name), expected, name);
  }
});

Deno.test("keywords: look-alike words and phrases don't match", () => {
  const safe = [
    "fasole păstăi", // păstăi ≠ pasta
    "pastă de tomate", // tomato paste, not pasta
    "păstârnac",
    "untură", // lard, not butter
    "lapte de cocos",
    "nucșoară", // nutmeg
    "nucă de cocos",
    "vinete", // aubergine, not wine
    "eggplant",
    "butternut squash",
    "carpaccio de vită",
    "orez cu conopidă",
    "spanac",
    "roșii",
  ];
  for (const name of safe) assertEquals(allergensInName(name), [], name);
  assertEquals(allergensInName("unt de arahide"), ["peanuts"]);
  assertEquals(allergensInName("couscous"), ["gluten"]); // gluten, not eggs ("ou")
});

Deno.test("allergies: chips, EU codes and Romanian names map to EU allergens", () => {
  assertEquals(allergensFor("lactose"), ["milk"]);
  assertEquals(allergensFor("Milk"), ["milk"]);
  assertEquals(allergensFor("shellfish"), ["crustaceans", "molluscs"]);
  assertEquals(allergensFor("tree_nuts"), ["nuts"]);
  assertEquals(allergensFor("Arahide"), ["peanuts"]);
  assertEquals(allergensFor("kiwi"), []);
});

const MIHAI: Eater = { name: "Mihai", allergies: ["nuts", "lactose"] };
const IOANA: Eater = { name: "Ioana", diets: ["vegetarian"], allergies: [] };

Deno.test("conflicts: found by the model's tag, by keyword, or both", () => {
  const conflicts = findAllergyConflicts(
    [
      { name: "sos special", allergens: ["nuts"] }, // tag only
      { name: "unt", allergens: [] }, // keyword only: the model missed it
      { name: "nuci", allergens: ["nuts"] }, // both
      { name: "spanac", allergens: [] },
    ],
    [MIHAI, IOANA],
  );
  assertEquals(conflicts, [
    {
      person: "Mihai",
      allergy: "nuts",
      allergen: "nuts",
      ingredient: "sos special",
      foundBy: ["tag"],
    },
    {
      person: "Mihai",
      allergy: "lactose",
      allergen: "milk",
      ingredient: "unt",
      foundBy: ["keyword"],
    },
    {
      person: "Mihai",
      allergy: "nuts",
      allergen: "nuts",
      ingredient: "nuci",
      foundBy: ["tag", "keyword"],
    },
  ]);
});

Deno.test("conflicts: none when nobody eating is allergic to anything used", () => {
  const ingredients = [
    { name: "spanac", allergens: [] },
    { name: "ouă", allergens: ["eggs"] },
    { name: "lapte de cocos", allergens: [] },
  ];
  assertEquals(findAllergyConflicts(ingredients, [MIHAI, IOANA]), []);
  assertEquals(findAllergyConflicts(ingredients, []), []);
});

Deno.test("conflicts: free-text allergies match their own words; duplicates collapse; where is kept", () => {
  const ana: Eater = {
    name: "Ana",
    allergies: ["kiwi", "milk", "lactose", " "],
  };
  const conflicts = findAllergyConflicts(
    [{ name: "Kiwi tăiat" }, { name: "iaurt grecesc", allergens: ["milk"] }],
    [ana],
    "2026-10-30 breakfast",
  );
  assertEquals(conflicts, [
    {
      person: "Ana",
      allergy: "kiwi",
      allergen: null,
      ingredient: "Kiwi tăiat",
      foundBy: ["keyword"],
      where: "2026-10-30 breakfast",
    },
    {
      person: "Ana",
      allergy: "milk",
      allergen: "milk",
      ingredient: "iaurt grecesc",
      foundBy: ["tag", "keyword"],
      where: "2026-10-30 breakfast",
    },
  ]);
});

// Review round 1: Romanian words change their ending between singular,
// plural, articled and genitive forms, and people type them with or without
// diacritics. Every form here must point to its allergen.
const INFLECTIONS: Record<string, string[]> = {
  gluten: [
    "chiflă",
    "chifle",
    "chiflele",
    "baghetă",
    "baghete",
    "lipie",
    "lipii",
    "pâine",
    "pâini",
    "pâinea",
    "paini",
    "prăjitură",
    "prăjituri",
    "prajituri",
    "plăcintă",
    "plăcinte",
    "clătită",
    "clătite",
    "clatitele",
    "făină",
    "făinii",
    "fainii",
    "paste",
    "pastele",
    "covrig",
    "covrigi",
    "tortul",
    "checuri",
  ],
  milk: [
    "brânză",
    "brânzei",
    "brânzeturi",
    "branzeturi",
    "brânzică",
    "smântână",
    "smântânii",
    "smantanii",
    "kefir",
    "chefir",
    "laptele",
    "laptelui",
    "unt",
    "untul",
    "untului",
    "caș",
    "cașul",
    "telemea",
    "telemelei",
    "iaurtului",
    "cașcavalului",
  ],
  eggs: ["ou", "oul", "oului", "ouă", "oua", "ouăle", "ouălor"],
  fish: [
    "pește",
    "peste",
    "pești",
    "pesti",
    "peștele",
    "peștelui",
    "peștilor",
    "ton",
    "tonul",
    "tonului",
    "merluciu",
    "pangasius",
    "tilapia",
    "șprot",
    "sprot",
    "anșoa",
    "știucă",
    "stiuca",
    "știuci",
    "calcan",
    "hamsie",
    "hamsii",
    "sardele",
    "păstrăvi",
    "crapul",
    "somonului",
  ],
  crustaceans: [
    "un crevete",
    "creveți",
    "creveti",
    "creveților",
    "rac",
    "raci",
    "racii",
    "racilor",
  ],
  molluscs: [
    "o midie",
    "midii",
    "midiile",
    "scoică",
    "scoici",
    "scoicile",
    "melc",
    "melci",
    "stridie",
    "stridii",
    "caracatiță",
  ],
  nuts: [
    "nucă",
    "nuci",
    "nucile",
    "nucilor",
    "o alună de pădure",
    "alune de pădure",
    "migdală",
    "migdale",
    "migdalelor",
  ],
  peanuts: ["arahidă", "arahide", "arahidelor", "alune de pământ"],
  celery: ["țelină", "țelinei", "telina"],
  mustard: ["muștar", "muștarul", "mustarului"],
  sulphites: ["vin", "vinul", "vinului", "vinuri"],
};

Deno.test("keywords: singular, plural, articled and genitive forms all match, with or without diacritics", () => {
  for (const [allergen, names] of Object.entries(INFLECTIONS)) {
    for (const name of names) {
      assertEquals(allergensInName(name), [allergen], name);
    }
  }
  // "alune" alone is often peanuts in Romanian: both, to be safe.
  assertEquals(allergensInName("o alună"), ["peanuts", "nuts"]);
  assertEquals(allergensInName("alune prăjite"), ["peanuts", "nuts"]);
});

Deno.test("keywords: matching other forms doesn't catch look-alikes", () => {
  const safe = [
    "lăptucă", // lettuce, not lapte
    "apă răcită", // cooled, not raci
    "untdelemn",
    "pastei de tomate",
    "untură de porc",
    "tone de roșii",
    "casă", // not caș
    "sănătos", // not sana
  ];
  for (const name of safe) assertEquals(allergensInName(name), [], name);
  // "pesto" isn't a form of "pește" (fish), but it has cheese.
  assertEquals(allergensInName("pesto"), ["milk"]);
});

// Review round 1: `member.allergies` is free text[], so any wording can
// arrive. Each of these mapped to nothing and skipped the tag check.
Deno.test("allergies: other wordings map to EU allergens by keyword", () => {
  const cases: [string, string[]][] = [
    ["Lactose intolerance", ["milk"]],
    ["intoleranță la lactoză", ["milk"]],
    ["lapte de vacă", ["milk"]],
    ["Gluten (celiac)", ["gluten"]],
    ["boală celiacă", ["gluten"]],
    ["ou", ["eggs"]],
    ["alergie la ouă", ["eggs"]],
    ["alune", ["peanuts", "nuts"]],
    ["fructe cu coajă lemnoasă", ["nuts"]],
    ["Shellfish allergy", ["crustaceans", "molluscs"]],
    ["pește", ["fish"]],
    ["peanut butter", ["peanuts"]],
    // The app's chips, if stored by label instead of code.
    ["Nuts", ["nuts"]],
    ["Peanuts", ["peanuts"]],
    ["Gluten", ["gluten"]],
    ["Lactose", ["milk"]],
    ["Eggs", ["eggs"]],
    ["Fish", ["fish"]],
    ["Shellfish", ["crustaceans", "molluscs"]],
    ["Soy", ["soy"]],
    ["Sesame", ["sesame"]],
    ["Celery", ["celery"]],
    ["Mustard", ["mustard"]],
    // Nothing to map: reported as unchecked.
    ["Other", []],
    ["kiwi", []],
    ["nucă de cocos", []],
  ];
  for (const [allergy, expected] of cases) {
    assertEquals(allergensFor(allergy), expected, allergy);
  }
});

Deno.test("fail safe: a differently worded allergy still gets the model's tags and the keywords", () => {
  const eaters: Eater[] = [
    { name: "Ana", allergies: ["Lactose intolerance"] },
    { name: "Dan", allergies: ["Gluten (celiac)", "ou", "alune"] },
  ];
  const conflicts = findAllergyConflicts(
    [
      { name: "brânzeturi", allergens: ["milk"] },
      { name: "sos special", allergens: ["milk", "gluten"] }, // tag only
      { name: "oului" },
      { name: "alune de pădure", allergens: ["nuts"] },
    ],
    eaters,
  );
  assertEquals(
    conflicts.map((c) => [c.person, c.allergen, c.ingredient, c.foundBy]),
    [
      ["Ana", "milk", "brânzeturi", ["tag", "keyword"]],
      ["Ana", "milk", "sos special", ["tag"]],
      ["Dan", "gluten", "sos special", ["tag"]],
      ["Dan", "eggs", "oului", ["keyword"]],
      ["Dan", "nuts", "alune de pădure", ["tag", "keyword"]],
    ],
  );
  assertEquals(findUncheckedAllergies(eaters), []);
});

Deno.test("fail safe: an allergy that maps to no EU allergen is reported as unchecked, never passed", () => {
  const eaters: Eater[] = [
    { name: "Ana", allergies: ["kiwi", "Kiwi", "milk", " "] },
    { name: "Dan", allergies: ["Other"] },
    { name: "Ioana", allergies: [] },
  ];
  const unchecked = [
    { person: "Ana", allergy: "kiwi" },
    { person: "Dan", allergy: "Other" },
  ];
  assertEquals(findUncheckedAllergies(eaters), unchecked);

  // No ingredient matches, yet the result still says what wasn't checked.
  const clean = checkAllergies(
    { ingredients: [{ name: "salată de fructe" }], steps: ["Taie fructele."] },
    eaters,
  );
  assertEquals(clean, { conflicts: [], unchecked });

  // Its own words are still matched, in every form.
  const found = checkAllergies(
    { ingredients: [{ name: "kiwi" }] },
    eaters,
    "2026-10-30 snack",
  );
  assertEquals(found.unchecked, unchecked);
  assertEquals(found.conflicts, [{
    person: "Ana",
    allergy: "kiwi",
    allergen: null,
    ingredient: "kiwi",
    foundBy: ["keyword"],
    where: "2026-10-30 snack",
  }]);
});

Deno.test("steps: an allergen named only in a step is a conflict", () => {
  const eaters: Eater[] = [
    { name: "Mihai", allergies: ["lactose", "eggs", "fish", "gluten"] },
  ];
  const { conflicts } = checkAllergies(
    {
      ingredients: [{ name: "dovlecei" }, { name: "unt", allergens: ["milk"] }],
      steps: [
        "Călește dovleceii în unt.", // milk is already a conflict: not repeated
        "Toarnă sosul peste dovlecei.", // "peste" is "over", not fish
        "Lasă la răcit, apoi frământă aluatul.", // what the recipe makes
        "Unge cu ou bătut.",
        "Servește cu parmezan ras.",
      ],
    },
    eaters,
  );
  assertEquals(conflicts.map((c) => [c.allergen, c.ingredient, c.foundBy]), [
    ["milk", "unt", ["tag", "keyword"]],
    ["eggs", "Unge cu ou bătut.", ["step"]],
  ]);

  assertEquals(allergensInStep("Servește cu parmezan ras."), ["milk"]);
  assertEquals(allergensInStep("Brush with beaten egg."), ["eggs"]);
  assertEquals(allergensInStep("Adaugă peștele și vinul."), [
    "fish",
    "sulphites",
  ]);
  assertEquals(allergensInStep("Toarnă peste orez și dă la răcit."), []);
  assertEquals(allergensInStep("Toast the seeds, then bake the cake."), []);
});
