// The allergy check in code (#28). The model tags allergens and is told to
// avoid them, but a recipe or plan is only safe to save when this check finds
// no conflict for anyone eating. It flags an ingredient when the model's tags
// or a Romanian or English keyword in its name match someone's allergy, and a
// step when it names an allergen no ingredient explained.
//
// It fails safe: an allergy that maps to none of the 14 EU allergens can't be
// checked against tags, so it's reported as unchecked instead of passing.
// What `member.allergies` holds is in docs/architecture.md ("Allergy codes").

/** The 14 allergens EU law requires on labels (Regulation 1169/2011, Annex II). */
export const EU_ALLERGENS = [
  "gluten",
  "crustaceans",
  "eggs",
  "fish",
  "peanuts",
  "soy",
  "milk",
  "nuts",
  "celery",
  "mustard",
  "sesame",
  "sulphites",
  "lupin",
  "molluscs",
] as const;

export type Allergen = typeof EU_ALLERGENS[number];

/** Someone eating the dish, as stored on `member`. */
export interface Eater {
  name: string;
  diets?: readonly string[];
  /**
   * EU codes (what the app's chips store, see docs/architecture.md), or the
   * text typed under "Other" ("kiwi"). Other wordings ("Lactose intolerance",
   * "lapte de vacă") are mapped by keyword.
   */
  allergies: readonly string[];
}

export interface IngredientToCheck {
  name: string;
  /** Allergen tags from the model or the product catalogue. */
  allergens?: readonly string[];
}

export interface AllergyConflict {
  person: string;
  /** The allergy as the member stored it. */
  allergy: string;
  /** The EU allergen behind it; null for a free-text allergy. */
  allergen: Allergen | null;
  /** The ingredient's name, or the step's text when found by "step". */
  ingredient: string;
  /**
   * "tag": the model's or catalogue's allergen tag. "keyword": a word in the
   * ingredient's name. "step": a word in a step, for an allergen no
   * ingredient already conflicts on.
   */
  foundBy: ("tag" | "keyword" | "step")[];
  /** Which meal, for plans, e.g. "2026-10-30 dinner". */
  where?: string;
}

/** An allergy the check can't cover: show it, never treat it as passed. */
export interface UncheckedAllergy {
  person: string;
  /** The allergy as the member stored it, e.g. "kiwi" or "Other". */
  allergy: string;
}

export interface AllergyCheck {
  conflicts: AllergyConflict[];
  /**
   * Allergies that map to no EU allergen. Their own words are still matched
   * against ingredient names and steps, but that can't be relied on ("kiwi"
   * won't find "fruit salad"), so the app must tell the cook to check.
   */
  unchecked: UncheckedAllergy[];
}

// Keywords are matched word by word against the text, after lowercasing and
// removing diacritics, so "smântână", "smantana" and "SMÂNTÂNĂ" are the same.
// - A keyword word of 4 or more letters matches longer words that start with
//   it ("nuci" → "nucile"). If it ends in a vowel it also matches the other
//   Romanian forms of the word: the final vowel is dropped and one of ENDINGS
//   must follow ("chifla" → "chifle", "chiflei", "chiflele"; "peste" →
//   "pesti", "pestelui", but not "pesto").
// - A word of up to 3 letters, or one ending in "$", matches only itself and
//   its articled forms ("ton" → "tonul", "vin" → "vinului"; "unt" ≠ "untura",
//   "pasta$" ≠ "pastai", "crap$" ≠ "crapa").
const KEYWORDS: Record<Allergen, string[]> = {
  gluten: [
    "faina",
    "flour",
    "grau",
    "wheat",
    "paine",
    "bread",
    "chifla",
    "cornuri$",
    "franzela",
    "bagheta",
    "baguette",
    "lipie",
    "pita",
    "covrig",
    "grisine",
    "toast",
    "crutoane",
    "croutons",
    "pesmet",
    "breadcrumbs",
    "panko",
    "paste$",
    "pasta$",
    "pastele$",
    "pastelor$",
    "spaghete",
    "spaghetti",
    "macaroane",
    "macaroni",
    "penne",
    "fusilli",
    "tagliatelle",
    "lasagna",
    "lasagne",
    "taitei",
    "fidea",
    "noodles",
    "ravioli",
    "tortellini",
    "gnocchi",
    "cuscus",
    "couscous",
    "bulgur",
    "gris",
    "semolina",
    "orz",
    "orzo",
    "barley",
    "secara",
    "rye",
    "ovaz",
    "oat",
    "oats",
    "spelta",
    "spelt",
    "alac",
    "kamut",
    "malt",
    "bere",
    "beer",
    "seitan",
    "aluat",
    "dough",
    "foietaj",
    "pastry",
    "blat",
    "tortilla",
    "biscuiti",
    "biscuits",
    "cookies",
    "crackers",
    "cozonac",
    "pandispan",
    "napolitane",
    "clatita$",
    "clatite$",
    "clatitei$",
    "clatitele$",
    "clatitelor$",
    "pancakes",
    "pizza",
    "placinta",
    "prajitura",
    "chec$",
    "tort$",
    "tarta$",
    "tarte$",
    "tartei$",
    "tartele$",
    "cake",
    "pie",
    "gogoasa",
    "gogosi",
    "croissant",
    "sos de soia",
    "soy sauce",
  ],
  crustaceans: [
    "crevete",
    "shrimp",
    "prawn",
    "homar",
    "lobster",
    "crab",
    "rac",
    "raci$",
    "racii$",
    "racilor$",
    "crayfish",
    "langusta",
    "langustine",
    "langoustine",
    "scampi",
    "fructe de mare",
    "seafood",
  ],
  eggs: [
    "ou",
    "oua",
    "oul",
    "ouale",
    "oualor",
    "oului",
    "egg",
    "eggs",
    "albus",
    "galbenus",
    "maioneza",
    "mayonnaise",
    "mayo",
    "bezea",
    "bezele",
    "meringue",
    "omleta",
    "omelette",
    "aioli",
  ],
  fish: [
    "peste",
    "fish",
    "ton",
    "tuna",
    "somon",
    "salmon",
    "cod",
    "macrou",
    "mackerel",
    "hering",
    "herring",
    "sardine",
    "sardina",
    "sardea",
    "sardele",
    "anchois",
    "ansoa",
    "hamsii",
    "sprot",
    "scrumbie",
    "stavrid",
    "merluciu",
    "hec",
    "pangasius",
    "tilapia",
    "stiuca",
    "calcan",
    "cambula",
    "chefal",
    "guvid",
    "caras",
    "platica",
    "somn$",
    "sturion",
    "nisetru",
    "morun",
    "pastruga",
    "zargan",
    "lup de mare",
    "sea bass",
    "sea bream",
    "hake",
    "pollock",
    "haddock",
    "halibut",
    "surimi",
    "batog",
    "anchovy",
    "anchovies",
    "pastrav",
    "trout",
    "crap$",
    "crapi$",
    "carp$",
    "salau",
    "dorada",
    "biban",
    "icre",
    "caviar",
    "worcestershire",
  ],
  // "alune" alone is often peanuts in Romanian, so it counts as both peanuts
  // and tree nuts unless the name says which ("de pământ", "de pădure").
  peanuts: ["arahide", "arahida", "alune", "peanut"],
  soy: ["soia", "soya", "soy", "tofu", "edamame", "miso", "tempeh"],
  milk: [
    "lapte",
    "milk",
    "unt",
    "untul",
    "butter",
    "smantana",
    "cream",
    "frisca",
    "branza",
    "cheese",
    "telemea",
    "telemelei",
    "cascaval",
    "urda",
    "cas",
    "iaurt",
    "yogurt",
    "yoghurt",
    "kefir",
    "chefir",
    "sana$",
    "mozzarella",
    "parmezan",
    "parmesan",
    "ricotta",
    "mascarpone",
    "feta",
    "cheddar",
    "gouda",
    "emmental",
    "gorgonzola",
    "burrata",
    "halloumi",
    "zer",
    "whey",
    "ghee",
    "lactoza",
    "lactose",
    "lactate",
    "cottage",
    "pesto$",
    "besamel",
    "bechamel",
    "inghetata",
  ],
  nuts: [
    "nuca",
    "nuci",
    "walnut",
    "migdale",
    "migdala",
    "almond",
    "alune",
    "hazelnut",
    "caju",
    "cashew",
    "fistic",
    "pistachio",
    "pecan",
    "macadamia",
    "nut",
    "nuts",
    "coaja lemnoasa",
    "praline",
    "marzipan",
    "martipan",
    "gianduja",
    "nutella",
  ],
  celery: ["telina", "celery", "celeriac"],
  mustard: ["mustar", "mustard", "dijon"],
  sesame: ["susan", "sesame", "tahini", "tahina"],
  sulphites: [
    "vin",
    "vinul",
    "wine",
    "sulfiti",
    "sulfites",
    "sulphites",
    "metabisulfit",
    "dioxid de sulf",
    "sulphur dioxide",
  ],
  lupin: ["lupin", "lupine"],
  molluscs: [
    "midii",
    "mussel",
    "mussels",
    "scoica",
    "clam",
    "clams",
    "stridii",
    "stridie",
    "midie",
    "oyster",
    "oysters",
    "calamar",
    "calamari",
    "squid",
    "caracatita",
    "octopus",
    "sepie",
    "cuttlefish",
    "melc",
    "snail",
    "scallop",
    "vongole",
    "fructe de mare",
    "seafood",
  ],
};

// Phrases removed before matching one allergen, because they contain a
// keyword but not the allergen.
const NOT: Partial<Record<Allergen, string[]>> = {
  gluten: [
    "pasta$ de",
    "pastei$ de",
    "tomato paste",
    "blat de lucru",
    "faina de migdale",
    "faina de porumb",
    "faina de orez",
    "faina de cocos",
    "faina de naut",
    "almond flour",
    "corn flour",
    "rice flour",
    "coconut flour",
    "chickpea flour",
    "tortilla de porumb",
    "corn tortilla",
    "pitaya",
  ],
  milk: [
    "lapte de cocos",
    "coconut milk",
    "coconut cream",
    "crema de cocos",
    "lapte de migdale",
    "almond milk",
    "lapte de soia",
    "soy milk",
    "lapte de ovaz",
    "oat milk",
    "lapte de orez",
    "rice milk",
    "unt de arahide",
    "peanut butter",
    "unt de cacao",
    "cocoa butter",
    "butternut",
  ],
  nuts: ["alune de pamant", "nuca de cocos", "nuci de cocos"],
  peanuts: ["alune de padure"],
};

// Words dropped from steps because there they're usually not food: "toarnă
// peste" (over; the fish is "pește", and "peștele", "pești" still match) and
// "toast the seeds".
const STEP_STOPWORDS = new Set(["peste", "toast"]);

// Keywords skipped in steps because they name what the recipe makes from its
// ingredients, which are checked on their own: "frământă aluatul" of a
// gluten-free bread, "coace tortul".
const NOT_IN_STEPS = new Set([
  "aluat",
  "dough",
  "blat",
  "pizza",
  "chec$",
  "tort$",
  "tarta$",
  "tarte$",
  "tartei$",
  "tartele$",
  "cake",
  "pie",
  "placinta",
  "prajitura",
  "clatita$",
  "clatite$",
  "clatitei$",
  "clatitele$",
  "clatitelor$",
  "pancakes",
  "cozonac",
  "pandispan",
  "gogoasa",
  "gogosi",
  "covrig",
  "biscuiti",
  "biscuits",
  "cookies",
  "omleta",
  "omelette",
  "bezea",
  "bezele",
  "meringue",
  "inghetata",
  "besamel",
  "bechamel",
]);

// Words in a member's allergy that name an EU allergen without being a food
// keyword: chip names, medical terms, group names. Matched like keywords, so
// "Shellfish allergy" and "boală celiacă" map too.
const ALLERGY_NAMES: Record<string, Allergen[]> = {
  gluten: ["gluten"],
  celiac: ["gluten"],
  coeliac: ["gluten"],
  celiachie: ["gluten"],
  cereale: ["gluten"],
  cereals: ["gluten"],
  crustaceans: ["crustaceans"],
  molluscs: ["molluscs"],
  moluste: ["molluscs"],
  dairy: ["milk"],
  lactate: ["milk"],
  shellfish: ["crustaceans", "molluscs"],
  seafood: ["crustaceans", "molluscs"],
  "fructe de mare": ["crustaceans", "molluscs"],
  crustacean: ["crustaceans"],
  crustacee: ["crustaceans"],
  mollusc: ["molluscs"],
  mollusk: ["molluscs"],
  sulfit: ["sulphites"],
};

const ALLERGEN_SET = new Set<string>(EU_ALLERGENS);

/** Lowercase, no diacritics (ș→s, ă→a…), words separated by single spaces. */
export function normalize(text: string): string {
  return text
    .normalize("NFD")
    .replace(/\p{M}/gu, "")
    .toLowerCase()
    .replace(/[^\p{L}\p{N}]+/gu, " ")
    .trim();
}

// What may follow a keyword's stem: Romanian singular, plural, articled and
// genitive endings, plus "-eturi" and "-ică" ("brânzeturi", "brânzică").
const ENDINGS = new Set([
  "a",
  "e",
  "i",
  "ea",
  "ei",
  "ia",
  "ie",
  "ii",
  "ele",
  "ile",
  "iei",
  "iile",
  "iilor",
  "elui",
  "elor",
  "ilor",
  "eturi",
  "eturile",
  "eturilor",
  "ica",
]);
// The only endings a short or "$" keyword takes ("tonul", "vinului", "checuri").
const ARTICLES = new Set(["ul", "ului", "uri", "urile", "urilor"]);
const MIN_STEM = 4;

function containsKeyword(words: string[], keyword: string): boolean {
  return findKeyword(words, keyword) >= 0;
}

/** The index of the first word where the keyword's words all match, or -1. */
function findKeyword(words: string[], keyword: string): number {
  const parts = keyword.split(" ");
  for (let i = 0; i + parts.length <= words.length; i++) {
    if (parts.every((part, j) => wordMatches(words[i + j], part))) return i;
  }
  return -1;
}

function wordMatches(word: string, part: string): boolean {
  const exact = part.endsWith("$");
  const base = exact ? part.slice(0, -1) : part;
  if (exact || base.length < 4) {
    return word === base ||
      (word.startsWith(base) && ARTICLES.has(word.slice(base.length)));
  }
  if (word.startsWith(base)) return true;
  if (!/[aeiou]$/.test(base)) return false;
  const stem = base.slice(0, -1);
  return stem.length >= MIN_STEM && word.startsWith(stem) &&
    ENDINGS.has(word.slice(stem.length));
}

/** Drops the words of every phrase found, matched like keywords. */
function removePhrases(words: string[], phrases: string[] | undefined) {
  let left = words;
  for (const phrase of phrases ?? []) {
    const length = phrase.split(" ").length;
    for (let at = findKeyword(left, phrase); at >= 0;) {
      left = [...left.slice(0, at), ...left.slice(at + length)];
      at = findKeyword(left, phrase);
    }
  }
  return left;
}

function allergensInWords(words: string[], inStep: boolean): Allergen[] {
  return EU_ALLERGENS.filter((allergen) => {
    const left = removePhrases(words, NOT[allergen]);
    return KEYWORDS[allergen].some((keyword) =>
      !(inStep && NOT_IN_STEPS.has(keyword)) && containsKeyword(left, keyword)
    );
  });
}

function stepWords(step: string): string[] {
  return normalize(step).split(" ").filter((word) => !STEP_STOPWORDS.has(word));
}

/** The EU allergens an ingredient name points to, by keyword. */
export function allergensInName(name: string): Allergen[] {
  return allergensInWords(normalize(name).split(" "), false);
}

/**
 * The EU allergens a recipe step names, by keyword. Looser than names: words
 * for what the recipe itself makes ("aluat", "tort") and "peste" (over) don't
 * count.
 */
export function allergensInStep(step: string): Allergen[] {
  return allergensInWords(stepWords(step), true);
}

/**
 * The EU allergens behind a member's allergy: an EU code, or any wording that
 * names one ("Lactose intolerance", "lapte de vacă", "Gluten (celiac)",
 * "shellfish"). An empty list means free text like "kiwi" or "Other": the
 * check then matches its own words and reports the allergy as unchecked.
 */
export function allergensFor(allergy: string): Allergen[] {
  const text = normalize(allergy);
  if (ALLERGEN_SET.has(text)) return [text as Allergen];
  const words = text.split(" ");
  const found = new Set<Allergen>(allergensInWords(words, false));
  for (const [name, allergens] of Object.entries(ALLERGY_NAMES)) {
    if (containsKeyword(words, name)) allergens.forEach((a) => found.add(a));
  }
  return EU_ALLERGENS.filter((allergen) => found.has(allergen));
}

/**
 * Every ingredient, and every step naming an allergen no ingredient already
 * conflicts on, that goes against an allergy of someone eating.
 *
 * An empty list alone doesn't mean safe: allergies the check can't map are in
 * `findUncheckedAllergies`. Use `checkAllergies` to get both.
 */
export function findAllergyConflicts(
  ingredients: readonly IngredientToCheck[],
  eaters: readonly Eater[],
  where?: string,
  steps: readonly string[] = [],
): AllergyConflict[] {
  const conflicts: AllergyConflict[] = [];
  const seen = new Set<string>();
  // Person + allergen (or free-text allergy) already found in an ingredient.
  const explained = new Set<string>();
  const add = (conflict: AllergyConflict) => {
    const what = conflict.allergen ?? normalize(conflict.allergy);
    const key = [conflict.person, what, conflict.ingredient].join("\u0000");
    if (seen.has(key)) return;
    seen.add(key);
    conflicts.push(where === undefined ? conflict : { ...conflict, where });
  };

  const texts = [
    ...ingredients.map((ingredient) => ({ ingredient, step: null })),
    ...steps.map((step) => ({ ingredient: null, step })),
  ];
  for (const { ingredient, step } of texts) {
    const text = ingredient?.name ?? step ?? "";
    const tags = new Set(
      (ingredient?.allergens ?? []).map((tag) => normalize(tag)),
    );
    const words = step === null ? normalize(text).split(" ") : stepWords(text);
    const byWords = new Set<string>(allergensInWords(words, step !== null));

    for (const eater of eaters) {
      for (const allergy of eater.allergies) {
        if (!normalize(allergy)) continue;
        const allergens = allergensFor(allergy);
        if (allergens.length === 0) {
          // Free text: the allergy's own words are the keyword.
          const key = [eater.name, normalize(allergy)].join("\u0000");
          if (step !== null && explained.has(key)) continue;
          if (containsKeyword(words, normalize(allergy))) {
            if (step === null) explained.add(key);
            add({
              person: eater.name,
              allergy,
              allergen: null,
              ingredient: text,
              foundBy: [step === null ? "keyword" : "step"],
            });
          }
          continue;
        }
        for (const allergen of allergens) {
          const key = [eater.name, allergen].join("\u0000");
          const foundBy: AllergyConflict["foundBy"] = [];
          if (step !== null) {
            if (byWords.has(allergen) && !explained.has(key)) {
              foundBy.push("step");
            }
          } else {
            if (tags.has(allergen)) foundBy.push("tag");
            if (byWords.has(allergen)) foundBy.push("keyword");
            if (foundBy.length > 0) explained.add(key);
          }
          if (foundBy.length > 0) {
            add({
              person: eater.name,
              allergy,
              allergen,
              ingredient: text,
              foundBy,
            });
          }
        }
      }
    }
  }
  return conflicts;
}

/**
 * Allergies that map to no EU allergen ("kiwi", "Other"), once per person.
 * The check can't vouch for these, so the app shows them with the result.
 */
export function findUncheckedAllergies(
  eaters: readonly Eater[],
): UncheckedAllergy[] {
  const unchecked: UncheckedAllergy[] = [];
  const seen = new Set<string>();
  for (const eater of eaters) {
    for (const allergy of eater.allergies) {
      const text = normalize(allergy);
      const key = [eater.name, text].join("\u0000");
      if (!text || seen.has(key) || allergensFor(allergy).length > 0) continue;
      seen.add(key);
      unchecked.push({ person: eater.name, allergy });
    }
  }
  return unchecked;
}

/**
 * The whole check for a dish. It's safe to save without a warning only when
 * `conflicts` and `unchecked` are both empty.
 */
export function checkAllergies(
  dish: {
    ingredients: readonly IngredientToCheck[];
    steps?: readonly string[];
  },
  eaters: readonly Eater[],
  where?: string,
): AllergyCheck {
  return {
    conflicts: findAllergyConflicts(
      dish.ingredients,
      eaters,
      where,
      dish.steps,
    ),
    unchecked: findUncheckedAllergies(eaters),
  };
}
