import { assertEquals } from "jsr:@std/assert@^1";
import {
  allergensFor,
  allergensInName,
  allergensInStep,
  allergyItems,
  checkAllergies,
  type Eater,
  findAllergyConflicts,
  findUncheckedAllergies,
  tagAllergens,
} from "./allergy.ts";

Deno.test("keywords: Romanian and English names point to their EU allergen", () => {
  const cases: [string, string[]][] = [
    ["unt", ["milk"]],
    ["Smântână 20%", ["milk"]],
    ["telemea de vacă", ["milk"]],
    ["parmesan", ["milk"]],
    ["lapte pasteurizat", ["milk"]],
    ["ouă", ["eggs"]],
    ["maioneză", ["eggs", "mustard"]],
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
    "făină",
    "făinii",
    "fainii",
    "paste",
    "pastele",
    "covrig",
    "covrigi",
    "tortul",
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
  // Pancakes are flour, and nearly always eggs and milk too.
  for (const name of ["clătită", "clătite", "clatitele"]) {
    assertEquals(allergensInName(name), ["gluten", "eggs", "milk"], name);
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
  assertEquals(allergensInStep("Stir, then bake the cake."), []);
});

// Review round 2: one allergy text can name several things. Every part is
// mapped or matched on its own, and every part that isn't an EU allergen is
// reported.
Deno.test("fail safe: an allergy text naming several things checks and reports each part", () => {
  const check = (allergy: string, ...names: string[]) => {
    const { conflicts, unchecked } = checkAllergies(
      { ingredients: names.map((name) => ({ name })) },
      [{ name: "Ana", allergies: [allergy] }],
    );
    return {
      conflicts: conflicts.map((c) => [c.allergen, c.ingredient]),
      unchecked: unchecked.map((u) => u.allergy),
    };
  };

  assertEquals(check("kiwi și nuci", "kiwi", "nuci", "spanac"), {
    conflicts: [[null, "kiwi"], ["nuts", "nuci"]],
    unchecked: ["kiwi"],
  });
  assertEquals(check("căpșuni, lapte", "căpșuni", "iaurt"), {
    conflicts: [[null, "căpșuni"], ["milk", "iaurt"]],
    unchecked: ["căpșuni"],
  });
  assertEquals(check("nuts, strawberries", "strawberries", "walnuts"), {
    conflicts: [[null, "strawberries"], ["nuts", "walnuts"]],
    unchecked: ["strawberries"],
  });
  assertEquals(check("căpșuni și piersici", "căpșuni", "piersici"), {
    conflicts: [[null, "căpșuni"], [null, "piersici"]],
    unchecked: ["căpșuni", "piersici"],
  });
  assertEquals(check("Kiwi / ananas; mango and papaya", "ananas", "papaya"), {
    conflicts: [[null, "ananas"], [null, "papaya"]],
    unchecked: ["Kiwi", "ananas", "mango", "papaya"],
  });
  // No separator: nuts is checked, and "kiwi" isn't lost.
  assertEquals(check("kiwi nuci", "kiwi", "nuci"), {
    conflicts: [[null, "kiwi"], ["nuts", "nuci"]],
    unchecked: ["kiwi nuci"],
  });
  // Other forms of a free-text word match too.
  assertEquals(check("căpșuni", "căpșunile", "capsuna"), {
    conflicts: [[null, "căpșunile"], [null, "capsuna"]],
    unchecked: ["căpșuni"],
  });
  // Coconut isn't a tree nut: matched whole, reported, and walnuts are fine.
  assertEquals(check("nucă de cocos", "nucă de cocos", "nuci"), {
    conflicts: [[null, "nucă de cocos"]],
    unchecked: ["nucă de cocos"],
  });
});

Deno.test("fail safe: an allergy is only fully checked when every word is accounted for", () => {
  const mapped = [
    "milk",
    "Lactose intolerance",
    "intoleranță la lactoză",
    "lapte de vacă",
    "Gluten (celiac)",
    "boală celiacă",
    "alergie la ouă",
    "tree nuts",
    "fructe cu coajă lemnoasă",
    "peanut butter",
    "Shellfish allergy",
    "nuci și arahide",
    "ouă, lapte / pește",
  ];
  for (const allergy of mapped) {
    assertEquals(
      allergyItems(allergy).filter((item) => item.unchecked),
      [],
      allergy,
    );
  }
  const partly = ["Other", "kiwi", "lapte kiwi", "fructe", "alergie", "E621"];
  for (const allergy of partly) {
    assertEquals(
      findUncheckedAllergies([{ name: "Ana", allergies: [allergy] }]),
      [{ person: "Ana", allergy }],
      allergy,
    );
  }
  assertEquals(allergensFor("kiwi și nuci"), ["nuts"]);
  assertEquals(allergensFor("ouă, lapte / pește"), ["eggs", "fish", "milk"]);
});

// Review round 2: "pește" (fish) and "peste" (over) differ by one diacritic,
// so a step is judged on how it was spelled, and fish wins when unsure.
Deno.test("steps: pește is fish however it's spelled; peste is only 'over' when the text shows it", () => {
  const fish = [
    "Adaugă pește afumat.",
    "Servește cu pește.",
    "Prăjește pește în ulei.",
    "Adaugă peşte afumat.", // cedilla
    "ADAUGĂ PEȘTE.",
    "Adaugă peștele.",
    // No diacritics anywhere: can't tell, so it warns.
    "Adauga peste afumat.",
    "Prajeste peste in ulei.",
    "Toarna sosul peste orez.",
    "Lasa la frigider peste noapte.",
    "Foloseste peste care a fost decongelat.",
  ];
  for (const step of fish) assertEquals(allergensInStep(step), ["fish"], step);

  const over = [
    "Toarnă sosul peste orez.", // written with diacritics, spelled "peste"
    "Presară pătrunjel peste tot.",
    "Fierbe peste 10 minute.",
  ];
  for (const step of over) assertEquals(allergensInStep(step), [], step);

  const eater: Eater[] = [{ name: "A", allergies: ["fish"] }];
  assertEquals(
    checkAllergies({
      ingredients: [{ name: "file alb", allergens: [] }],
      steps: ["Prăjește pește în ulei."],
    }, eater).conflicts.map((c) => [c.allergen, c.ingredient, c.foundBy]),
    [["fish", "Prăjește pește în ulei.", ["step"]]],
  );
  // The other steps and the ingredient names show the recipe uses diacritics.
  assertEquals(
    checkAllergies({
      ingredients: [{ name: "roșii" }],
      steps: ["Toarna sosul peste orez."],
    }, eater).conflicts,
    [],
  );
  assertEquals(
    checkAllergies({
      ingredients: [{ name: "orez" }],
      steps: ["Toarna sosul peste orez."],
    }, eater).conflicts.length,
    1,
  );
});

// Review round 2: everyday foods that had no keyword at all.
const EVERYDAY: Record<string, string[]> = {
  gluten: [
    "arpacaș",
    "vafe",
    "tagliatele",
    "tăieței",
    "pită",
    "pite",
    "rigatoni",
    "farfalle",
    "linguine",
    "fettuccine",
    "colac",
    "colaci",
    "langoși",
    "musli",
    "granola",
    "oatmeal",
    "noodle",
    "noodles",
    "cracker",
    "crackers",
    "cookie",
    "cookies",
    "biscuit",
    "biscuiți",
    "biscuits",
    "pancake mix",
    "bagel",
    "muffin",
    "brownie",
    "covrigei",
    "focaccia",
    "ciabatta",
    "naan",
    "udon",
    "găluște",
    "șnițel",
    "borș",
    "tărâțe",
    "cereale",
    "pastă de casă",
    "pasta de casa",
    "paste de casă",
  ],
  milk: [
    "șvaițer",
    "brie",
    "camembert",
    "parmigiano reggiano",
    "pecorino",
    "grana padano",
    "crème fraîche",
    "zară",
    "roquefort",
    "gruyère",
    "provolone",
    "skyr",
    "budincă",
    "dulce de leche",
    "tzatziki",
  ],
  soy: ["soybeans", "soybean oil", "tamari", "shoyu", "natto", "edamame"],
  sesame: ["hummus", "humus", "halva", "gomasio", "za'atar"],
  eggs: ["yolk", "yolks", "ochiuri", "sos olandez", "frittata"],
  fish: [
    "anchovy",
    "anchovies",
    "swordfish",
    "sturgeon",
    "lavrac",
    "limbă de mare",
    "dashi",
    "bottarga",
    "roe",
  ],
  crustaceans: ["krill", "gambas", "crawfish"],
  molluscs: ["calmar", "rapane", "escargots", "abalone"],
  nuts: ["anacard", "nougat", "amaretti", "frangipane"],
  peanuts: ["satay", "groundnuts"],
  sulphites: ["oțet balsamic", "stafide", "raisins", "șampanie", "cidru"],
};

Deno.test("keywords: everyday baked goods, pasta, cheeses, soy, sesame and fish have a keyword", () => {
  for (const [allergen, names] of Object.entries(EVERYDAY)) {
    for (const name of names) {
      assertEquals(allergensInName(name), [allergen], name);
    }
  }
  // Foods that are more than one allergen.
  const several: [string, string[]][] = [
    ["brioșă", ["gluten", "eggs", "milk"]],
    ["brioșe", ["gluten", "eggs", "milk"]],
    ["pișcoturi", ["gluten", "eggs"]],
    ["papanași", ["gluten", "eggs", "milk"]],
  ];
  for (const [name, expected] of several) {
    assertEquals(allergensInName(name), expected, name);
  }
  assertEquals(allergensInName("brânzoaică"), ["gluten", "milk"]);
  assertEquals(allergensInName("sos teriyaki"), ["gluten", "soy"]);
  assertEquals(allergensInName("baclava"), ["gluten", "nuts"]);
  assertEquals(allergensInName("tiramisu"), ["gluten", "eggs", "milk"]);
  assertEquals(allergensInName("sos Caesar"), ["eggs", "fish"]);
});

Deno.test("keywords: only the pastes that aren't pasta are excused", () => {
  const notPasta = [
    "pastă de tomate",
    "pastă de ardei",
    "pastei de tomate",
    "tomato paste",
  ];
  for (const name of notPasta) assertEquals(allergensInName(name), [], name);
  assertEquals(allergensInName("pastă de susan"), ["sesame"]);
  assertEquals(allergensInName("pastă de curry"), ["mustard"]);
  assertEquals(allergensInName("curry paste"), ["mustard"]);
  assertEquals(allergensInName("pastă de hamsii"), ["fish"]);
  assertEquals(allergensInName("pastă de casă"), ["gluten"]);
  assertEquals(allergensInName("pastă de ceva nou"), ["gluten"]); // unknown: warn
});

// Review round 2: the step scan is there for things the ingredient list
// didn't name, so only what the recipe itself makes is excused.
Deno.test("steps: bought things named in a step warn; what the recipe makes doesn't", () => {
  const warn: [string, string[]][] = [
    ["Presară biscuiți sfărâmați.", ["gluten"]],
    ["Servește cu înghețată.", ["milk"]],
    ["Servește cu o omletă.", ["eggs"]],
    ["Adaugă besamel.", ["milk"]],
    ["Servește pe blat de pizza.", ["gluten"]],
    ["Serve on toast.", ["gluten"]],
    ["Servește cu toast.", ["gluten"]],
    ["Top with meringue.", ["eggs"]],
    ["Servește cu covrigi.", ["gluten"]],
  ];
  for (const [step, expected] of warn) {
    assertEquals(allergensInStep(step), expected, step);
  }
  const made = [
    "Frământă aluatul pe blatul de lucru.",
    "Coace tortul 30 de minute.",
    "Întoarce clătitele.",
    "Scoate plăcinta din cuptor.",
    "Knead the dough, then bake the cake.",
  ];
  for (const step of made) assertEquals(allergensInStep(step), [], step);
});

// Review round 3: no exceptions left to hide behind. Only grammar words are
// dropped from an allergy text; every other word is an EU allergen's or is
// matched as free text and reported.
Deno.test("fail safe: food-group words and every kind of separator are matched and reported", () => {
  const check = (allergy: string, ...names: string[]) => {
    const { conflicts, unchecked } = checkAllergies(
      { ingredients: names.map((name) => ({ name })) },
      [{ name: "A", allergies: [allergy] }],
    );
    return {
      conflicts: conflicts.map((c) => [c.allergen, c.ingredient]),
      unchecked: unchecked.map((u) => u.allergy),
    };
  };
  assertEquals(check("nuci - semințe", "semințe de floarea-soarelui"), {
    conflicts: [[null, "semințe de floarea-soarelui"]],
    unchecked: ["semințe"],
  });
  assertEquals(check("nuts - seeds", "sunflower seeds", "walnuts"), {
    conflicts: [[null, "sunflower seeds"], ["nuts", "walnuts"]],
    unchecked: ["seeds"],
  });
  assertEquals(check("lapte - fructe", "salată de fructe"), {
    conflicts: [[null, "salată de fructe"]],
    unchecked: ["fructe"],
  });
  assertEquals(check("ouă. fructe", "fructe de pădure"), {
    conflicts: [[null, "fructe de pădure"]],
    unchecked: ["fructe"],
  });
  assertEquals(check("nuci – fructe", "fructe").unchecked, ["fructe"]);
  assertEquals(check("ouă: legume • semințe").unchecked, ["legume", "semințe"]);
  assertEquals(check("lapte (și fructe)").unchecked, ["fructe"]);
  // No separator at all: the whole item is reported, the word still matched.
  assertEquals(check("ouă fructe", "fructe"), {
    conflicts: [[null, "fructe"]],
    unchecked: ["ouă fructe"],
  });
  assertEquals(check("nuci cu fructe").unchecked, ["nuci cu fructe"]);
  assertEquals(check("seeds nuts", "pumpkin seeds"), {
    conflicts: [[null, "pumpkin seeds"]],
    unchecked: ["seeds nuts"],
  });
  assertEquals(check("severe milk allergy").unchecked, ["severe milk allergy"]);

  // Fully named allergens stay clean, a hyphen or possessive inside included.
  const clean = [
    "cow's milk",
    "Cow’s milk allergy",
    "tree-nuts",
    "tree nuts",
    "fructe de mare",
    "semințe de susan",
    "sesame seeds",
    "lapte de vacă",
    "Gluten (celiac)",
    "nuci - arahide",
    "ouă. lapte: pește",
  ];
  for (const allergy of clean) {
    assertEquals(check(allergy).unchecked, [], allergy);
  }
  assertEquals(allergyItems("cow's milk")[0].terms, []);
});

Deno.test("steps: no verb or 'which' rules; toast is toast and peste without diacritics is fish", () => {
  const gluten = [
    "Serve on toast lightly rubbed with garlic.",
    "Spread on toast, it should be warm.",
    "Pile onto toast until covered.",
    "Toast the seeds until golden.", // a false warning, accepted
    "Serve on flatbread.",
    "Serve in burger buns.",
    "Serve with sourdough.",
    "Top with a crouton.",
  ];
  for (const step of gluten) {
    assertEquals(allergensInStep(step), ["gluten"], step);
  }
  assertEquals(
    allergensInStep("Foloseste peste care a fost decongelat."),
    ["fish"],
  );
  assertEquals(allergensInStep("Presara peste tot."), ["fish"]); // accepted
  assertEquals(allergensInStep("Fierbe peste 5 minute."), []);
  assertEquals(allergensInStep("Make an omelet and slice it."), ["eggs"]);
  assertEquals(
    checkAllergies({
      ingredients: [{ name: "file alb", allergens: [] }],
      steps: ["Foloseste peste care a fost decongelat."],
    }, [{ name: "A", allergies: ["fish"] }]).conflicts.length,
    1,
  );
});

// Review round 3: chip and group names are keywords too, and English
// compounds and plurals follow rules instead of a list.
const ROUND_3: Record<string, string[]> = {
  gluten: [
    "flatbread",
    "flatbreads",
    "sourdough",
    "shortbread",
    "gingerbread",
    "cornbread",
    "burger buns",
    "hot dog buns",
    "wraps",
    "crouton",
    "croutons",
    "croasant",
    "croasante",
    "saleuri",
    "sticksuri",
    "pască",
    "lavash",
    "lavaș",
    "cus-cus",
    "berii",
    "făinuri",
    "pîine",
    "pâinișoare",
    "phyllo",
    "filo",
    "crumpets",
    "panini",
    "matzo",
    "nugget",
  ],
  eggs: [
    "omelet",
    "omelets",
    "omelette",
    "flan",
    "crème brûlée",
    "pavlova",
    "béarnaise",
    "remoulade",
    "eggnog",
  ],
  fish: [
    "sos Worcester",
    "Worcester sauce",
    "worcestershire",
    "sprats",
    "sprat",
    "flounder",
    "swordfish",
    "monkfish",
    "sushi",
    "sashimi",
    "bacalao",
    "rollmops",
    "turbot",
    "bream",
    "storceag",
    "plachie",
  ],
  milk: [
    "half-and-half",
    "mozzarela",
    "mozarella",
    "mozzarella",
    "urdei",
    "buttermilk",
    "ciocolată albă",
    "white chocolate",
    "caramel",
    "toffee",
    "fudge",
    "ganache",
    "manchego",
    "Monterey Jack",
    "queso",
    "kashkaval",
    "lassi",
    "smîntînă",
    "brînză",
    "dairy",
  ],
  celery: [
    "vegeta",
    "cub de legume",
    "stock cube",
    "vegetable stock",
    "supă de legume",
    "bouillon",
  ],
  sulphites: [
    "prune uscate",
    "prunes",
    "smochine uscate",
    "dried figs",
    "caise deshidratate",
    "fructe confiate",
    "fructe deshidratate",
    "dried cranberries",
    "merișoare",
    "oțet",
    "vinegar",
    "spumant",
    "coniac",
    "brandy",
  ],
  mustard: ["vinaigrette", "curry powder"],
  sesame: ["baba ganoush", "dukkah", "simit", "halviță"],
  soy: ["bean curd", "kecap manis", "gochujang", "lecitină", "lecithin"],
  nuts: ["financier", "orgeat"],
};

Deno.test("keywords: chip names, English compounds, plurals and the rarer foods", () => {
  for (const [allergen, names] of Object.entries(ROUND_3)) {
    for (const name of names) {
      assertEquals(allergensInName(name), [allergen], name);
    }
  }
  const several: [string, string[]][] = [
    ["mixed shellfish", ["crustaceans", "molluscs"]],
    ["shellfish stock", ["crustaceans", "celery", "molluscs"]],
    ["crab sticks", ["crustaceans", "fish"]],
    ["bețișoare de crab", ["crustaceans", "fish"]],
    ["custard", ["eggs", "milk"]],
    ["lapte de pasăre", ["eggs", "milk"]],
    ["gogoși", ["gluten", "eggs"]],
    ["macarons", ["eggs", "nuts"]],
    ["mayonnaise", ["eggs", "mustard"]],
    ["cremă de zahăr ars", ["eggs"]],
    ["soymilk", ["soy"]], // not milk
    ["crayfish", ["crustaceans"]], // not fish
    ["cuttlefish", ["molluscs"]],
  ];
  for (const [name, expected] of several) {
    assertEquals(allergensInName(name), expected, name);
  }
  const safe = ["macaroane fără ou", "minut", "bun", "conținut"];
  assertEquals(allergensInName(safe[0]), ["gluten", "eggs"]); // "ou" is named
  for (const name of safe.slice(1)) {
    assertEquals(allergensInName(name), [], name);
  }

  const { conflicts } = checkAllergies(
    {
      ingredients: [{ name: "mixed shellfish", allergens: [] }],
      steps: ["Add the shellfish and steam."],
    },
    [{ name: "A", allergies: ["crustaceans", "molluscs"] }],
  );
  assertEquals(conflicts.map((c) => [c.allergen, c.foundBy]), [
    ["crustaceans", ["keyword"]],
    ["molluscs", ["keyword"]],
  ]);
});

Deno.test("tags: other spellings of an allergen tag count", () => {
  const cases: [string, string[]][] = [
    ["milk", ["milk"]],
    ["en:milk", ["milk"]],
    ["egg", ["eggs"]],
    ["en:eggs", ["eggs"]],
    ["tree nuts", ["nuts"]],
    ["en:nuts", ["nuts"]],
    ["dairy", ["milk"]],
    ["en:soybeans", ["soy"]],
    ["en:sesame-seeds", ["sesame"]],
    ["en:sulphur-dioxide-and-sulphites", ["sulphites"]],
    ["en:crustaceans", ["crustaceans"]],
    ["Gluten", ["gluten"]],
    ["en:unknown-thing", []],
  ];
  for (const [tag, expected] of cases) {
    assertEquals(tagAllergens(tag), expected, tag);
  }
  const { conflicts } = checkAllergies(
    { ingredients: [{ name: "Produs X", allergens: ["en:milk", "egg"] }] },
    [{ name: "A", allergies: ["milk", "eggs"] }],
  );
  assertEquals(conflicts.map((c) => [c.allergen, c.foundBy]), [
    ["milk", ["tag"]],
    ["eggs", ["tag"]],
  ]);
});

// Review round 4: a look-alike phrase ("lapte de cocos") typed next to a
// mapped allergen is an allergy of its own, not something to drop.
Deno.test("fail safe: a look-alike phrase beside a mapped allergen is matched and reported", () => {
  const check = (allergy: string, name: string) => {
    const { conflicts, unchecked } = checkAllergies(
      { ingredients: [{ name }], steps: [`Adaugă ${name}.`] },
      [{ name: "A", allergies: [allergy] }],
    );
    return [
      conflicts.map((c) => c.ingredient),
      unchecked.map((u) => u.allergy),
    ];
  };
  const cases: [string, string][] = [
    ["arahide lapte de cocos", "lapte de cocos"],
    ["gluten făină de porumb", "făină de porumb"],
    ["soia nucă de cocos", "nucă de cocos rasă"],
    ["peanuts coconut milk", "coconut milk"],
    ["ouă făină de orez", "făină de orez"],
    ["pește pastă de tomate", "pastă de tomate"],
    ["nuci unt de cacao", "unt de cacao"],
    ["nuci nucă de cocos", "nucă de cocos"],
    ["lapte nucă de cocos", "nucă de cocos"],
  ];
  for (const [allergy, name] of cases) {
    assertEquals(check(allergy, name), [[name], [allergy]], allergy);
  }
  assertEquals(
    allergyItems("arahide lapte de cocos")[0],
    {
      text: "arahide lapte de cocos",
      allergens: ["peanuts"],
      terms: ["lapte de cocos"],
      unchecked: true,
    },
  );
  // One word of the phrase is the allergen itself: nothing left over.
  const clean = [
    "unt de arahide",
    "făină de migdale",
    "lapte de soia",
    "alune de pământ",
    "peanut butter",
    "ouă, unt de arahide",
  ];
  for (const allergy of clean) {
    assertEquals(
      allergyItems(allergy).filter((item) => item.unchecked),
      [],
      allergy,
    );
  }
});

Deno.test("keywords: ale is beer, and caramel is the sweet, not the verb", () => {
  assertEquals(allergyItems("nuts ale")[0].allergens, ["gluten", "nuts"]);
  // Beer contains gluten but isn't a name for it, so "ale" is also reported.
  assertEquals(allergyItems("nuts ale")[0].terms, ["ale"]);
  assertEquals(allergyItems("nuts ale")[0].unchecked, true);
  assertEquals(
    checkAllergies(
      {
        ingredients: [{ name: "pale ale", allergens: [] }],
        steps: ["Deglaze with ale."],
      },
      [{ name: "A", allergies: ["nuts ale"] }],
    ).conflicts.map((c) => [c.allergen, c.ingredient]),
    [["gluten", "pale ale"], [null, "pale ale"]],
  );
  assertEquals(allergensInStep("Deglaze with ale."), ["gluten"]);

  for (const name of ["caramel", "caramele", "sos caramel", "caramelul"]) {
    assertEquals(allergensInName(name), ["milk"], name);
  }
  const verb = [
    "ceapă caramelizată",
    "caramelized onions",
    "zahăr caramelizat",
  ];
  for (const name of verb) assertEquals(allergensInName(name), [], name);
  assertEquals(allergensInStep("Caramelizează zahărul."), []);
  assertEquals(allergensInStep("Caramelize the onions."), []);
  assertEquals(
    checkAllergies({
      ingredients: [{ name: "ceapă" }, { name: "zahăr" }],
      steps: ["Caramelizează ceapa cu zahărul."],
    }, [{ name: "A", allergies: ["milk"] }]).conflicts,
    [],
  );
});

const ROUND_4: Record<string, string[]> = {
  gluten: [
    "pies",
    "burger bun",
    "rolls",
    "crumble",
    "batter",
    "gravy",
    "roux",
    "rântaș",
    "tartlets",
    "stuffing",
    "oatmilk",
  ],
  milk: [
    "ciocolată",
    "chocolate",
    "cremă de vanilie",
    "latte",
    "curd",
  ],
  eggs: ["salată de boeuf", "papară"],
  fish: ["toni", "guvizi", "novac", "lufar", "cegă", "taramosalata"],
  soy: ["soiei", "doenjang", "bean sprouts"],
  mustard: ["ketchup", "sos barbecue", "piccalilli", "salad dressing"],
  sulphites: [
    "curmale",
    "dates",
    "capere",
    "capers",
    "hrean",
    "horseradish",
    "mirin",
    "fulgi de cartofi",
  ],
  crustaceans: ["bisque", "belacan"],
  sesame: ["falafel", "gomashio"],
};

Deno.test("keywords: the round 4 gap list", () => {
  for (const [allergen, names] of Object.entries(ROUND_4)) {
    for (const name of names) {
      assertEquals(allergensInName(name), [allergen], name);
    }
  }
  // "almond milk" isn't milk, but the chocolate is.
  assertEquals(allergensInName("almond milk chocolate"), ["milk", "nuts"]);
  assertEquals(allergensInName("chec"), ["gluten", "eggs"]);
  assertEquals(allergensInName("checuri"), ["gluten", "eggs"]);
  assertEquals(allergensInName("corn cu ciocolată"), ["gluten", "milk"]);
  assertEquals(allergensInName("paella"), ["crustaceans", "molluscs"]);
  assertEquals(allergensInName("sos XO"), ["crustaceans", "molluscs"]);
  assertEquals(allergensInName("bean curd"), ["soy"]); // tofu, not milk
  // Left out on purpose: they'd match everyday words.
  assertEquals(allergensInName("ulei bun"), []); // "bun" is "good"
  assertEquals(allergensInName("tart apples"), []);
  // In steps, batter and crumble are what the recipe makes, or a verb.
  assertEquals(allergensInStep("Crumble the tofu into the batter."), ["soy"]);
});

// Review round 5.
Deno.test("keywords: every form of the caramel sweet is milk, the verb isn't", () => {
  const sweet = [
    "caramel",
    "caramels",
    "soft caramels",
    "caramelă",
    "caramelei",
    "caramele",
    "caramelele",
    "caramelelor",
    "caramelul",
  ];
  for (const name of sweet) assertEquals(allergensInName(name), ["milk"], name);
  const verb = [
    "caramelizează",
    "caramelize",
    "caramelizată",
    "caramelized",
    "caramelizat",
  ];
  for (const name of verb) assertEquals(allergensInName(name), [], name);
  assertEquals(allergensInStep("Top with the caramels."), ["milk"]);
  for (
    const [allergy, name] of [["milk", "soft caramels"], ["lapte", "caramelă"]]
  ) {
    assertEquals(
      checkAllergies({ ingredients: [{ name }] }, [{
        name: "A",
        allergies: [allergy],
      }]).conflicts.map((c) => [c.allergen, c.ingredient]),
      [["milk", name]],
    );
  }
  assertEquals(allergyItems("caramels")[0].allergens, ["milk"]);
});

Deno.test("fail safe: a food that only contains an allergen is still an allergy of its own", () => {
  const check = (allergy: string, name: string) => {
    const { conflicts, unchecked } = checkAllergies(
      { ingredients: [{ name, allergens: [] }] },
      [{ name: "A", allergies: [allergy] }],
    );
    return [
      conflicts.map((c) => [c.allergen, c.ingredient]),
      unchecked.map((u) => u.allergy),
    ];
  };
  // The food's own word is matched, and the allergy is reported.
  assertEquals(check("dates", "date syrup"), [[[null, "date syrup"]], [
    "dates",
  ]]);
  assertEquals(check("dates", "medjool date"), [
    [[null, "medjool date"]],
    ["dates"],
  ]);
  assertEquals(check("dates", "date paste"), [[[null, "date paste"]], [
    "dates",
  ]]);
  assertEquals(check("rolls", "roll"), [[[null, "roll"]], ["rolls"]]);
  assertEquals(check("bean sprouts", "sprouts"), [
    [[null, "sprouts"]],
    ["bean sprouts"],
  ]);
  assertEquals(check("chocolate", "cocoa powder"), [[], ["chocolate"]]);
  assertEquals(check("ciocolată", "cacao"), [[], ["ciocolată"]]);
  // It still adds the allergen it usually contains.
  assertEquals(check("chocolate", "lapte praf"), [
    [["milk", "lapte praf"]],
    ["chocolate"],
  ]);
  assertEquals(allergyItems("chocolate")[0], {
    text: "chocolate",
    allergens: ["milk"],
    terms: ["chocolate"],
    unchecked: true,
  });

  const byAssociation = [
    "dates",
    "curmale",
    "chocolate",
    "ciocolată",
    "capers",
    "capere",
    "hrean",
    "horseradish",
    "rolls",
    "bean sprouts",
    "ketchup",
    "falafel",
    "paella",
    "mirin",
    "latte",
    "gravy",
    "stuffing",
    "boeuf",
    "clătite",
    "brioșă",
    "brânză",
    "cheese",
    "pâine",
    "bread",
    "tofu",
    "hummus",
    "buttermilk",
    "flatbread",
  ];
  for (const allergy of byAssociation) {
    assertEquals(
      findUncheckedAllergies([{ name: "A", allergies: [allergy] }]),
      [{ person: "A", allergy }],
      allergy,
    );
    assertEquals(allergensFor(allergy).length > 0, true, allergy);
  }

  // Words that name the allergen itself fully account for the allergy.
  const naming = [
    "lapte",
    "ouă",
    "alune",
    "gluten",
    "Lactose intolerance",
    "lapte de vacă",
    "grâu",
    "pește",
    "ton",
    "creveți",
    "midii",
    "nuci",
    "arahide",
    "soia",
    "susan",
    "țelină",
    "muștar",
    "sulfiți",
    "lupin",
    "shellfish",
    "dairy",
    "milk",
    "eggs",
    "tree nuts",
  ];
  for (const allergy of naming) {
    assertEquals(
      findUncheckedAllergies([{ name: "A", allergies: [allergy] }]),
      [],
      allergy,
    );
  }
});
