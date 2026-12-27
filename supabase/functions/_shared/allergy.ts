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
  /** The allergy as typed, or the unmapped part of it: "kiwi" out of "kiwi și nuci". */
  allergy: string;
}

export interface AllergyCheck {
  conflicts: AllergyConflict[];
  /**
   * Allergies, or parts of one, that no EU allergen fully accounts for. Their own words are still matched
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
    "ale$",
    "pies$",
    "burger bun",
    "hamburger bun",
    "hot dog bun",
    "rolls$",
    "crumble$",
    "batter$",
    "gravy",
    "roux$",
    "rantas",
    "tartlet",
    "tart shell",
    "tart case",
    "stuffing",
    "corn cu",
    "oatmilk",
    "buns$",
    "wrap$",
    "wraps$",
    "croasant",
    "saleu",
    "sticksuri",
    "pasca",
    "lavas",
    "cus cus",
    "berii$",
    "berilor$",
    "phyllo",
    "filo$",
    "crumpet",
    "panini",
    "matzo",
    "painisoara",
    "piine",
    "branzoaica",
    "pite$",
    "pitei$",
    "pitele$",
    "vafa",
    "vafe",
    "colac",
    "langos",
    "papanas",
    "piscot",
    "arpacas",
    "briosa",
    "brioche",
    "musli",
    "muesli",
    "granola",
    "oatmeal",
    "porridge",
    "bagel",
    "muffin",
    "brownie",
    "cupcake",
    "scone",
    "donut",
    "doughnut",
    "waffle",
    "pretzel",
    "bretzel",
    "naan",
    "chapati",
    "ciabatta",
    "focaccia",
    "strudel",
    "merdenea",
    "pogace",
    "saratele",
    "cornulete",
    "fursec",
    "turta",
    "ecler",
    "savarina",
    "amandina",
    "tiramisu",
    "cheesecake",
    "quiche",
    "friganele",
    "baclava",
    "baklava",
    "tagliatele",
    "taietei",
    "rigatoni",
    "farfalle",
    "farfale",
    "linguine",
    "fettuccine",
    "fetucine",
    "pappardelle",
    "orecchiette",
    "conchiglie",
    "cannelloni",
    "caneloni",
    "bucatini",
    "capellini",
    "vermicelli",
    "ditalini",
    "rotini",
    "tortiglioni",
    "maccheroni",
    "udon",
    "ramen",
    "wonton",
    "dumpling",
    "gyoza",
    "pierogi",
    "coltunasi",
    "pelmeni",
    "galusca",
    "galuste",
    "freekeh",
    "farro",
    "einkorn",
    "triticale",
    "tarate",
    "bors$",
    "cvas$",
    "kvass",
    "tempura",
    "snitel",
    "schnitzel",
    "pane$",
    "nuggets",
    "cereal",
    "teriyaki",
    "hoisin",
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
    "crouton",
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
    "noodle",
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
    "biscuit",
    "cookie",
    "cracker",
    "cozonac",
    "pandispan",
    "napolitane",
    "clatita$",
    "clatite$",
    "clatitei$",
    "clatitele$",
    "clatitelor$",
    "pancake",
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
    "paella",
    "bisque",
    "belacan",
    "sos xo",
    "xo sauce",
    "shellfish",
    "krill",
    "crawfish",
    "gamba",
    "gamber",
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
    "chec$",
    "salata de boeuf",
    "boeuf",
    "papara",
    "custard",
    "crema de zahar ars",
    "zahar ars",
    "flan$",
    "brulee",
    "macaron$",
    "macarons$",
    "pavlova",
    "bearnaise",
    "remoulade",
    "eggnog",
    "lapte de pasare",
    "gogoasa",
    "gogosi",
    "yolk",
    "ochiuri",
    "hollandaise",
    "sos olandez",
    "sos tartar",
    "tartar sauce",
    "frittata",
    "quiche",
    "tiramisu",
    "cozonac",
    "briosa",
    "brioche",
    "pandispan",
    "piscot",
    "papanas",
    "clatita$",
    "clatite$",
    "clatitei$",
    "clatitele$",
    "clatitelor$",
    "ecler",
    "friganele",
    "carbonara",
    "french toast",
    "sos caesar",
    "caesar dressing",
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
    "omelet",
    "aioli",
  ],
  fish: [
    "toni$",
    "guvizi",
    "novac",
    "lufar",
    "cega$",
    "taramo",
    "sprat",
    "flounder",
    "crab stick",
    "betisoare de crab",
    "batoane de crab",
    "sushi",
    "sashimi",
    "bacalao",
    "rollmops",
    "turbot",
    "bream$",
    "storceag",
    "plachie",
    "anchov",
    "swordfish",
    "catfish",
    "monkfish",
    "whitefish",
    "sole$",
    "plaice",
    "perch$",
    "pike$",
    "eel",
    "anghila",
    "sturgeon",
    "tarama",
    "bottarga",
    "nuoc mam",
    "dashi",
    "bonito",
    "katsuobushi",
    "lostrita",
    "lipan",
    "mreana",
    "babusca",
    "rosioara",
    "oblete",
    "lavrac",
    "barbun",
    "gingirica",
    "rizeafca",
    "eglefin",
    "limba de mare",
    "merlan",
    "rechin",
    "shark",
    "mahi",
    "kipper",
    "roe",
    "lox$",
    "gravlax",
    "snapper",
    "bass$",
    "grouper",
    "sos caesar",
    "caesar dressing",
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
    "caras$",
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
    "worcester",
  ],
  // "alune" alone is often peanuts in Romanian, so it counts as both peanuts
  // and tree nuts unless the name says which ("de pământ", "de pădure").
  peanuts: ["satay", "groundnut", "arahide", "arahida", "alune", "peanut"],
  soy: [
    "soiei$",
    "doenjang",
    "bean sprout",
    "soymilk",
    "soy bean",
    "boabe de soia",
    "bean curd",
    "kecap",
    "gochujang",
    "lecitina",
    "lecithin",
    "soybean",
    "tamari",
    "teriyaki",
    "shoyu",
    "natto",
    "hoisin",
    "soia",
    "soya",
    "soy",
    "tofu",
    "edamame",
    "miso",
    "tempeh",
  ],
  milk: [
    "ciocolata",
    "chocolate",
    "crema de vanilie",
    "latte$",
    "curd",
    "half and half",
    "mozzarel",
    "mozarel",
    "urdei$",
    "ciocolata alba",
    "white chocolate",
    "caramel$",
    "caramele$",
    "caramels$",
    "caramela$",
    "caramelei$",
    "caramelele$",
    "caramelelor$",
    "toffee",
    "fudge",
    "ganache",
    "manchego",
    "monterey jack",
    "queso",
    "kashkaval",
    "lassi",
    "smintina",
    "brinz",
    "milk protein",
    "proteina din lapte",
    "proteine din lapte",
    "svaiter",
    "brie$",
    "camembert",
    "roquefort",
    "dorblu",
    "stilton",
    "gruyere",
    "provolone",
    "pecorino",
    "parmigiano",
    "reggiano",
    "grana padano",
    "creme fraiche",
    "fraiche",
    "zara$",
    "zarei$",
    "jintita",
    "edam$",
    "paneer",
    "quark$",
    "skyr",
    "labneh",
    "dulce de leche",
    "gelato",
    "custard",
    "budinca",
    "pudding",
    "cazeina",
    "casein",
    "philadelphia",
    "caimac",
    "kaymak",
    "alfredo",
    "ranch$",
    "tzatziki",
    "cozonac",
    "briosa",
    "brioche",
    "papanas",
    "clatita$",
    "clatite$",
    "clatitei$",
    "clatitele$",
    "clatitelor$",
    "ecler",
    "tiramisu",
    "quiche",
    "carbonara",
    "friganele",
    "lapte",
    "milk",
    "unt",
    "untul",
    "butter",
    "smantana",
    "cream",
    "frisca",
    "branz",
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
    "macaron$",
    "macarons$",
    "financier",
    "orgeat",
    "fructe cu coaja lemnoasa",
    "anacard",
    "nougat",
    "nuga$",
    "baclava",
    "baklava",
    "amaretti",
    "amaretto",
    "frangipane",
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
  celery: [
    "vegeta$",
    "delikat",
    "cub de legume",
    "cub de supa",
    "stock$",
    "stock cube",
    "vegetable stock",
    "supa de legume",
    "bouillon",
    "telina",
    "celery",
    "celeriac",
  ],
  mustard: [
    "ketchup",
    "sos barbecue",
    "barbecue sauce",
    "bbq",
    "piccalilli",
    "salad dressing",
    "maioneza",
    "mayonnaise",
    "mayo",
    "vinaigrette",
    "vinegreta",
    "curry",
    "mustar",
    "mustard",
    "dijon",
  ],
  sesame: [
    "falafel",
    "gomashio",
    "seminte de susan",
    "sesame seed",
    "ganoush",
    "ghanoush",
    "dukkah",
    "simit",
    "halvita",
    "hummus",
    "humus",
    "halva",
    "gomasio",
    "zaatar",
    "za atar",
    "furikake",
    "susan",
    "sesame",
    "tahini",
    "tahina",
  ],
  sulphites: [
    "curmale",
    "dates$",
    "capere",
    "capers",
    "hrean",
    "horseradish",
    "mirin",
    "fulgi de cartofi",
    "prune uscate",
    "prunes$",
    "smochine uscate",
    "dried fig",
    "dried figs",
    "caise deshidratate",
    "fructe confiate",
    "fructe deshidratate",
    "dried cranberr",
    "merisoare",
    "otet",
    "vinegar",
    "spumant",
    "coniac",
    "brandy",
    "must de struguri",
    "balsamic",
    "sampanie",
    "champagne",
    "prosecco",
    "cidru",
    "cider",
    "stafide",
    "raisin",
    "sultana",
    "fructe uscate",
    "dried fruit",
    "caise uscate",
    "dried apricot",
    "vermut",
    "vermouth",
    "sherry",
    "marsala",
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
    "paella",
    "sos xo",
    "xo sauce",
    "calmar",
    "rapan",
    "escargot",
    "abalone",
    "cockle",
    "whelk",
    "saint jacques",
    "st jacques",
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
    "shellfish",
    "scallop",
    "vongole",
    "fructe de mare",
    "seafood",
  ],
};

// "Pastă de …" that isn't pasta. Any other "pastă de" counts as pasta ("pastă
// de casă"), so an unknown paste warns instead of passing.
const NOT_PASTA = [
  ...[
    "tomate",
    "rosii",
    "ardei",
    "bulion",
    "curry",
    "chili",
    "harissa",
    "usturoi",
    "ghimbir",
    "susan",
    "arahide",
    "migdale",
    "alune",
    "fistic",
    "nuci",
    "caju",
    "masline",
    "hamsii",
    "ansoa",
    "peste",
    "creveti",
    "ton",
    "somon",
    "ficat",
    "miso",
    "soia",
    "tamarind",
    "cacao",
    "vanilie",
    "trufe",
    "ciuperci",
    "wasabi",
    "hrean",
    "mustar",
    "curmale",
    "zahar",
    "dinti",
  ].flatMap((of) => [`pasta$ de ${of}`, `pastei$ de ${of}`]),
  ...[
    "tomato",
    "curry",
    "chili",
    "chilli",
    "miso",
    "shrimp",
    "anchovy",
    "almond",
    "tahini",
    "sesame",
    "garlic",
    "ginger",
    "harissa",
    "tamarind",
    "vanilla",
    "date",
    "bean",
    "olive",
    "peanut",
    "truffle",
  ].map((of) => `${of} paste$`),
];

// Phrases removed before matching one allergen, because they contain a
// keyword but not the allergen.
const NOT: Partial<Record<Allergen, string[]>> = {
  gluten: [
    ...NOT_PASTA,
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
    "bean curd",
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

// Keywords skipped in steps because they name what the recipe itself makes
// from its ingredients, which are checked on their own: "frământă aluatul" of
// a gluten-free bread, "coace tortul". Things a recipe usually buys (biscuiți,
// înghețată, toast, pizza, omletă) are not here: a step naming them warns.
const NOT_IN_STEPS = new Set([
  "aluat",
  "dough",
  "batter$",
  "crumble$",
  "blat",
  "chec$",
  "tort$",
  "tarta$",
  "tarte$",
  "tartei$",
  "tartele$",
  "cake",
  "placinta",
  "prajitura",
  "clatita$",
  "clatite$",
  "clatitei$",
  "clatitele$",
  "clatitelor$",
]);

// Names for an EU allergen that aren't a food word themselves: chip names,
// medical terms, group names. They're added to KEYWORDS, so they map a
// member's allergy text ("Shellfish allergy", "boală celiacă") and also match
// in an ingredient or a step ("mixed shellfish", "dairy").
const ALLERGY_NAMES: Record<string, Allergen[]> = {
  gluten: ["gluten"],
  celiac: ["gluten"],
  coeliac: ["gluten"],
  celiachie: ["gluten"],
  "boala celiaca": ["gluten"],
  "celiac disease": ["gluten"],
  "coeliac disease": ["gluten"],
  cereale: ["gluten"],
  cereals: ["gluten"],
  crustacean: ["crustaceans"],
  crustacee: ["crustaceans"],
  mollusc: ["molluscs"],
  mollusk: ["molluscs"],
  moluste: ["molluscs"],
  shellfish: ["crustaceans", "molluscs"],
  seafood: ["crustaceans", "molluscs"],
  "fructe de mare": ["crustaceans", "molluscs"],
  dairy: ["milk"],
  lactate: ["milk"],
  "lapte de vaca": ["milk"],
  "cow milk": ["milk"],
  "cows milk": ["milk"],
  "tree nut": ["nuts"],
  "tree nuts": ["nuts"],
  sulfit: ["sulphites"],
};
for (const allergen of EU_ALLERGENS) KEYWORDS[allergen].push(allergen);
for (const [name, allergens] of Object.entries(ALLERGY_NAMES)) {
  for (const allergen of allergens) KEYWORDS[allergen].push(name);
}

// The keywords that name the allergen itself: its own foods ("lapte", "ou",
// "grâu", "pește", "alune"), besides the EU codes and ALLERGY_NAMES, which
// are added below. Every other keyword is a food that contains the allergen
// or usually does ("brânză", "chocolate", "dates", "clătite"). The difference
// matters only for a member's allergy text: a naming word fully accounts for
// the allergy, while "chocolate" adds milk and is also kept as an allergy of
// its own, matched by its own word and reported as unchecked. When unsure, a
// keyword stays out of this list: over-reporting is the safe side.
const NAMING: Record<Allergen, Set<string>> = {
  gluten: new Set([
    "grau",
    "wheat",
    "faina",
    "flour",
    "orz",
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
  ]),
  crustaceans: new Set([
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
    "crawfish",
    "langustine",
    "langoustine",
    "langusta",
    "scampi",
    "krill",
  ]),
  eggs: new Set([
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
    "yolk",
  ]),
  fish: new Set([
    "peste",
    "fish",
    "ton",
    "toni$",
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
    "anchov",
    "hamsii",
    "pastrav",
    "trout",
    "crap$",
    "crapi$",
    "carp$",
    "salau",
    "dorada",
    "biban",
    "sprot",
    "sprat",
    "scrumbie",
    "stavrid",
    "merluciu",
    "hec",
    "pangasius",
    "tilapia",
    "stiuca",
    "calcan",
  ]),
  peanuts: new Set(["arahide", "arahida", "alune", "peanut", "groundnut"]),
  soy: new Set([
    "soia",
    "soya",
    "soy",
    "soybean",
    "soy bean",
    "boabe de soia",
    "soiei$",
    "edamame",
  ]),
  milk: new Set([
    "lapte",
    "milk",
    "lactoza",
    "lactose",
    "milk protein",
    "proteina din lapte",
    "proteine din lapte",
    "cazeina",
    "casein",
    "zer",
    "whey",
  ]),
  nuts: new Set([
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
    "anacard",
    "coaja lemnoasa",
    "fructe cu coaja lemnoasa",
  ]),
  celery: new Set(["telina", "celery", "celeriac"]),
  mustard: new Set(["mustar", "mustard"]),
  sesame: new Set(["susan", "sesame", "seminte de susan", "sesame seed"]),
  sulphites: new Set([
    "sulfiti",
    "sulfites",
    "sulphites",
    "metabisulfit",
    "dioxid de sulf",
    "sulphur dioxide",
  ]),
  lupin: new Set(["lupin", "lupine"]),
  molluscs: new Set([
    "midii",
    "midie",
    "mussel",
    "mussels",
    "scoica",
    "clam",
    "clams",
    "stridii",
    "stridie",
    "oyster",
    "oysters",
    "calamar",
    "calamari",
    "calmar",
    "squid",
    "caracatita",
    "octopus",
    "sepie",
    "cuttlefish",
    "melc",
    "snail",
    "scallop",
  ]),
};
for (const allergen of EU_ALLERGENS) NAMING[allergen].add(allergen);
for (const [name, allergens] of Object.entries(ALLERGY_NAMES)) {
  for (const allergen of allergens) NAMING[allergen].add(name);
}

// English compounds: a word ending in one of these counts too, with or
// without a plural "s" ("flatbread", "sourdough", "swordfish", "buttermilk",
// "shortcakes"), unless it's in NOT_COMPOUNDS.
const ENDS_WITH: Partial<Record<Allergen, string[]>> = {
  gluten: ["bread", "dough", "cake", "toast"],
  fish: ["fish"],
  milk: ["milk"],
};
const NOT_COMPOUNDS = new Set([
  // Crustaceans or molluscs, which have their own keywords.
  "shellfish",
  "crayfish",
  "crawfish",
  "cuttlefish",
  "jellyfish",
  "starfish",
  // Plant drinks.
  "soymilk",
  "oatmilk",
  "almondmilk",
  "coconutmilk",
  "ricemilk",
]);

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
  "uri",
  "urile",
  "urilor",
]);
// The only endings a short or "$" keyword takes ("tonul", "vinului", "checuri").
const ARTICLES = new Set(["ul", "ului", "uri", "urile", "urilor"]);
const MIN_STEM = 4;

function containsKeyword(words: string[], keyword: string): boolean {
  return keywordStarts(words, keyword, true).length > 0;
}

/** Every index where the keyword's words all match; just the first if `one`. */
function keywordStarts(
  words: string[],
  keyword: string,
  one = false,
): number[] {
  const parts = keyword.split(" ");
  const starts: number[] = [];
  for (let i = 0; i + parts.length <= words.length; i++) {
    if (parts.every((part, j) => wordMatches(words[i + j], part))) {
      starts.push(i);
      if (one) break;
    }
  }
  return starts;
}

function wordMatches(word: string, part: string): boolean {
  const exact = part.endsWith("$");
  const base = exact ? part.slice(0, -1) : part;
  if (exact || base.length < 4) {
    return word === base ||
      (word.startsWith(base) && ARTICLES.has(word.slice(base.length)));
  }
  if (word.startsWith(base)) return true;
  // A listed plural also matches its singular ("nuggets" → "nugget").
  if (base.length >= 5 && base.endsWith("s") && word === base.slice(0, -1)) {
    return true;
  }
  if (!/[aeiou]$/.test(base)) return false;
  const stem = base.slice(0, -1);
  return stem.length >= MIN_STEM && word.startsWith(stem) &&
    ENDINGS.has(word.slice(stem.length));
}

/**
 * Blanks the words of every phrase found, matched like keywords. Positions
 * stay the same; a blank matches nothing.
 */
function removePhrases(words: string[], phrases: string[] | undefined) {
  const left = [...words];
  for (const phrase of phrases ?? []) {
    const length = phrase.split(" ").length;
    for (const start of keywordStarts(words, phrase)) {
      for (let k = 0; k < length; k++) left[start + k] = "";
    }
  }
  return left;
}

/**
 * The positions of the words that point to the allergen; empty if none.
 * With `namingOnly`, just the words that name the allergen itself.
 */
function allergenWords(
  words: string[],
  allergen: Allergen,
  inStep: boolean,
  namingOnly = false,
): Set<number> {
  const hits = new Set<number>();
  const left = removePhrases(words, NOT[allergen]);
  for (const keyword of KEYWORDS[allergen]) {
    if (inStep && NOT_IN_STEPS.has(keyword)) continue;
    if (namingOnly && !NAMING[allergen].has(keyword)) continue;
    const length = keyword.split(" ").length;
    for (const start of keywordStarts(left, keyword)) {
      for (let k = 0; k < length; k++) hits.add(start + k);
    }
  }
  for (const ending of namingOnly ? [] : ENDS_WITH[allergen] ?? []) {
    left.forEach((word, i) => {
      const compound = word.length > ending.length + 1 &&
        (word.endsWith(ending) || word.endsWith(`${ending}s`));
      if (compound && !NOT_COMPOUNDS.has(word.replace(/s$/, ""))) hits.add(i);
    });
  }
  return hits;
}

function allergensInWords(words: string[], inStep: boolean): Allergen[] {
  return EU_ALLERGENS.filter((allergen) =>
    allergenWords(words, allergen, inStep).size > 0
  );
}

const RO_DIACRITICS = /[ăâîșşțţ]/i;

/**
 * A step's words. "peste" is the one word whose meaning hangs on a diacritic:
 * "pește" is fish, "peste" is "over". It's judged on the original spelling:
 * - spelled "pește": fish, always.
 * - spelled "peste" in a text that uses diacritics: "over", dropped.
 * - spelled "peste" in a text without diacritics: can't tell, so it's fish,
 *   unless a number follows ("peste 10 minute"). A false warning is the safe
 *   side.
 */
function stepWords(step: string, usesDiacritics?: boolean): string[] {
  const text = step.normalize("NFC").toLowerCase();
  const raw = text.split(/[^\p{L}\p{N}\p{M}]+/u).filter(Boolean);
  const diacritics = usesDiacritics ?? RO_DIACRITICS.test(text);
  return raw.map((spelled, i) => {
    const over = spelled === "peste" &&
      (diacritics || /^\d/.test(raw[i + 1] ?? ""));
    return over ? "" : normalize(spelled);
  });
}

/** The EU allergens an ingredient name points to, by keyword. */
export function allergensInName(name: string): Allergen[] {
  return allergensInWords(normalize(name).split(" "), false);
}

/**
 * The EU allergens a recipe step names, by keyword. Looser than names only
 * for words that name what the recipe itself makes ("aluat", "tort") and for
 * "peste" meaning "over".
 */
export function allergensInStep(step: string): Allergen[] {
  return allergensInWords(stepWords(step), true);
}

// The only words of an allergy text that are dropped without a trace:
// grammar, and the words for "allergy" itself. Every other word either names
// an EU allergen or is matched as free text and reported as unchecked, food
// groups ("fructe", "seeds") included.
const GRAMMAR = new Set([
  ..."a al cu de din la pe in un o the an to of for from with in on".split(
    " ",
  ),
  ..."alergie alergii alergic alergica alergeni intoleranta".split(" "),
  ..."allergy allergies allergic intolerance intolerant".split(" "),
]);

// What separates two allergies typed in one text: any punctuation, a dash
// with a space beside it, a new line, or "și", "sau", "and", "or". A hyphen
// or apostrophe inside a word stays ("tree-nuts", "za'atar").
const SEPARATORS =
  /[^\p{L}\p{N}\p{M}\s'’-]+|\s-+|-+\s|\n+|\s+(?:și|şi|si|sau|and|or)\s+/iu;

// A joining word left at the start of a part, as in "lapte (și fructe)".
const JOINING_WORD = /^\s*(?:și|şi|si|sau|and|or)\s+/iu;

/** One allergy named in a member's allergy text. */
export interface AllergyItem {
  /** As typed, e.g. "kiwi" out of "kiwi și nuci". */
  text: string;
  /** The EU allergens it names. */
  allergens: Allergen[];
  /** Its other words and phrases, matched against names and steps as they are. */
  terms: string[];
  /** True unless every word names an EU allergen or is a grammar word. */
  unchecked: boolean;
}

/**
 * Splits a member's allergy text into the allergies it names and maps each:
 * "kiwi și nuci" is kiwi (free text, unchecked) and nuts. Within one item,
 * any word that no EU allergen accounts for makes the item unchecked and is
 * matched on its own ("kiwi nuci" → nuts, plus the term "kiwi"; "ouă fructe"
 * → eggs, plus the term "fructe"). A food that only contains an allergen
 * ("chocolate", "dates") adds that allergen and stays a term too.
 */
export function allergyItems(allergy: string): AllergyItem[] {
  return allergy.split(SEPARATORS)
    .map((text) => text.replace(JOINING_WORD, "").trim())
    .filter((text) => normalize(text))
    .map(allergyItem);
}

function allergyItem(text: string): AllergyItem {
  // "cow's milk" is "cow milk".
  const words = normalize(text.replace(/['’]s(?!\p{L})/giu, "")).split(" ");
  if (ALLERGEN_SET.has(words.join(" "))) {
    const allergens = [words.join(" ") as Allergen];
    return { text, allergens, terms: [], unchecked: false };
  }
  const found = new Set<Allergen>();
  const covered = new Set<number>();
  const hits = new Set<number>();
  const notPhrases: { start: number; length: number }[] = [];
  for (const allergen of EU_ALLERGENS) {
    for (const phrase of NOT[allergen] ?? []) {
      const length = phrase.split(" ").length;
      for (const start of keywordStarts(words, phrase)) {
        notPhrases.push({ start, length });
        for (let k = 0; k < length; k++) covered.add(start + k);
      }
    }
    // Any keyword adds its allergen; only a word that names the allergen
    // accounts for the text. "chocolate" is milk and still a term.
    if (allergenWords(words, allergen, false).size > 0) found.add(allergen);
    for (const i of allergenWords(words, allergen, false, true)) {
      hits.add(i);
      covered.add(i);
    }
  }
  const terms = words.filter((word, i) =>
    !covered.has(i) && !GRAMMAR.has(word)
  );
  // A look-alike phrase that no allergen accounts for is an allergy of its
  // own, matched whole: "nucă de cocos" isn't tree nuts, and the "lapte de
  // cocos" in "arahide lapte de cocos" isn't milk. "unt de arahide" is
  // accounted for: its "arahide" is peanuts.
  for (const { start, length } of notPhrases) {
    const phrase = words.slice(start, start + length);
    if (!phrase.some((_, k) => hits.has(start + k))) {
      terms.push(phrase.join(" "));
    }
  }
  return {
    text,
    allergens: EU_ALLERGENS.filter((allergen) => found.has(allergen)),
    terms: [...new Set(terms)],
    unchecked: terms.length > 0 || found.size === 0,
  };
}

/**
 * The EU allergens behind a member's allergy text: an EU code, or any wording
 * that names one or more ("Lactose intolerance", "lapte de vacă", "Gluten
 * (celiac)", "shellfish", "kiwi și nuci"). An empty list means free text only.
 * Use `allergyItems` to also get the parts that map to nothing.
 */
export function allergensFor(allergy: string): Allergen[] {
  const found = new Set(
    allergyItems(allergy).flatMap((item) => item.allergens),
  );
  return EU_ALLERGENS.filter((allergen) => found.has(allergen));
}

/**
 * The EU allergens an ingredient's tag stands for. The model's tags are EU
 * codes; a catalogue's may be worded differently ("en:milk", "egg", "tree
 * nuts", "dairy"), so they're mapped like an allergy text.
 */
export function tagAllergens(tag: string): Allergen[] {
  return allergensFor(tag.replace(/^\s*[a-z]{2,3}:/i, ""));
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
  // Person + allergen (or free-text term) already found in an ingredient.
  const explained = new Set<string>();
  const add = (conflict: AllergyConflict, what: string) => {
    const key = [conflict.person, what, conflict.ingredient].join("\u0000");
    if (seen.has(key)) return;
    seen.add(key);
    conflicts.push(where === undefined ? conflict : { ...conflict, where });
  };

  const allergies = eaters.flatMap((eater) =>
    eater.allergies.map((allergy) => ({
      person: eater.name,
      allergy,
      items: allergyItems(allergy),
    }))
  );
  const usesDiacritics = [...steps, ...ingredients.map((i) => i.name)].some(
    (text) => RO_DIACRITICS.test(text.normalize("NFC")),
  );
  const texts = [
    ...ingredients.map((ingredient) => ({ ingredient, step: null })),
    ...steps.map((step) => ({ ingredient: null, step })),
  ];
  for (const { ingredient, step } of texts) {
    const text = ingredient?.name ?? step ?? "";
    const tags = new Set((ingredient?.allergens ?? []).flatMap(tagAllergens));
    const words = step === null
      ? normalize(text).split(" ")
      : stepWords(text, usesDiacritics);
    const byWords = new Set<string>(allergensInWords(words, step !== null));

    for (const { person, allergy, items } of allergies) {
      for (const item of items) {
        for (const allergen of item.allergens) {
          const key = [person, allergen].join("\u0000");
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
            add(
              { person, allergy, allergen, ingredient: text, foundBy },
              allergen,
            );
          }
        }
        // Free text: the allergy's own words are the keywords.
        for (const term of item.terms) {
          const key = [person, term].join("\u0000");
          if (step !== null && explained.has(key)) continue;
          if (!containsKeyword(words, term)) continue;
          if (step === null) explained.add(key);
          add({
            person,
            allergy,
            allergen: null,
            ingredient: text,
            foundBy: [step === null ? "keyword" : "step"],
          }, normalize(item.text));
        }
      }
    }
  }
  return conflicts;
}

/**
 * Every allergy, or part of one, that the EU allergens don't fully account
 * for ("kiwi", "Other", the "kiwi" in "kiwi și nuci"), once per person. The
 * check can't vouch for these, so the app shows them with the result.
 */
export function findUncheckedAllergies(
  eaters: readonly Eater[],
): UncheckedAllergy[] {
  const unchecked: UncheckedAllergy[] = [];
  const seen = new Set<string>();
  for (const eater of eaters) {
    for (const item of eater.allergies.flatMap(allergyItems)) {
      const key = [eater.name, normalize(item.text)].join("\u0000");
      if (!item.unchecked || seen.has(key)) continue;
      seen.add(key);
      unchecked.push({ person: eater.name, allergy: item.text });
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
