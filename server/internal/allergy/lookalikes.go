package allergy

import "strings"

// lookAlikes are what contains a keyword but not the allergen. Two kinds:
//   - one word that only starts like a keyword ("butternut");
//   - a whole phrase we are sure of ("lapte de cocos"). A choice cancels it ("lapte de cocos sau de vacă"), and in a
//     name also a list ("făină de porumb și albă").
//
// If a food by that name often has the allergen after all, it isn't here, and it warns: "coconut yogurt" can be a
// flavour, "tăiței de hrișcă" and "corn tortillas" often have wheat, "vegetable pasta" is wheat with some spinach.
var lookAlikes = map[Allergen][]string{
	Gluten: join(pastes(), list(`
		toasted$, pitaya, flourless$, breadfruit, graunte$, graunti$, grauntele$, grauntelor$,
		goji beri$, ginger beer, ginger ale, root beer, bere de ghimbir, spaghetti squash, rice cake,
		tarate de orez, tarate de psyllium, gris de porumb, gris de orez, cuscus de porumb, cuscus de conopida, cauliflower couscous
	`),
		// Flours not made from wheat, rye, barley, oats or their kin.
		each(`faina de, faina din, faina integrala de, faina alba de`, `
			migdale, porumb, malai, orez, cocos, naut, hrisca, cartofi, tapioca, mei, sorg, quinoa, amarant, manioc, linte,
			mazare, soia, castane, in, canepa, psyllium, roscove, banane, teff, susan, alune, nuci, arahide, lupin`),
		each(`
			almond, corn$, maize, rice, coconut, chickpea, gram, buckwheat, potato, tapioca, millet, sorghum, quinoa, amaranth,
			cassava, lentil, soy, soya, chestnut, flax, hemp, carob, banana, teff, hazelnut, peanut, lupin`, `flour`),
		// Pasta made of something else.
		each(`taitei, taietei, fidea, paste$, pastele$, pastelor$, spaghete, noodles`,
			`de orez, din orez, de porumb, din porumb, de naut, din naut, de linte, din linte, de konjac, de dovlecel`),
		each(`rice, corn$, chickpea, lentil, konjac, shirataki, kelp, glass, cellophane, zucchini, courgette, sweet potato`,
			`noodle, pasta$, spaghetti, vermicelli`)),
	Milk: join(veganDairy(), list(`
		butternut, butterbean, butterhead, butterfish, butterfly, branzino, branzini, curdle, curdling,
		butter$ bean, butter$ lettuce, cream of tartar, cocoa butter, milk thistle, bean curd, black pudding, coconut cream, rice cake,
		pizza dough, pizza base, pizza sauce, blat de pizza, aluat de pizza, sos de pizza, lapte vegetal, iaurt vegetal,
		apa inghetata, mazare inghetata, fasole inghetata, zmeura inghetata, legume inghetate, fructe inghetate, capsuni inghetate, afine inghetate,
		banana inghetata, banane inghetate, carne inghetata
	`),
		each(`lapte de, lapte din, lapte praf de`, `cocos, migdale, soia, ovaz, orez, caju, canepa, mazare, alune, nuci, fistic, macadamia`),
		each(`smantana de, frisca de`, `cocos`),
		each(`smantana de, iaurt de, iaurt din, branza de`, `soia`),
		// "Vegetală" alone warns: such products often have milk protein. So does butter of an oil: that is margarine.
		each(`smantana vegetala, frisca vegetala, fristi vegetale`, plantBases(`de, din, pe baza de`,
			`cocos, migdale, soia, ovaz, orez, caju, canepa, mazare, alune, nuci, fistic, macadamia`)),
		// Imitation cheese of starch and coconut oil often has casein, and "cașcaval vegetal" is mostly that.
		each(`branza vegetala`, plantBases(`de, din`, `soia, migdale, caju, macadamia`)),
		each(`plant based soy, plant based soya, plant based almond, plant based cashew, plant based macadamia`, `cheese$, cream$ cheese$`),
		each(`unt vegetal`, plantBases(`de, din`, `arahide, cacao, migdale, cocos, caju, alune, nuci, fistic, macadamia`)),
		each(`
			plant based soy, plant based soya, plant based oat, plant based rice, plant based coconut, plant based almond, plant based cashew,
			plant based hazelnut, plant based macadamia, plant based pea, plant based hemp`,
			`cream$, sour cream$, whipped cream$, whipping cream$, cooking cream$, yogurt, yoghurt`),
		each(`unt de, unt din`, `arahide, cacao, migdale, cocos, caju, alune, nuci, fistic, macadamia, susan, seminte, floarea soarelui, dovleac, shea`),
		each(`coconut, almond, soy, soya, oat, rice, cashew, hazelnut, hemp, pea, macadamia, pistachio, walnut, nut, plant, plant based, non dairy`, `milk$`),
		each(`soy, soya, oat, plant based`, `yogurt, yoghurt, cream$`),
		each(`peanut, almond, cashew, hazelnut, pistachio, macadamia, walnut, pecan, nut, seed, sunflower, sunflower seed, pumpkin seed, sesame, coconut, shea, apple,
			creamy peanut, creamy almond, creamy cashew, creamy hazelnut, creamy nut`, `butter$`)),
	Eggs:        join(list(`boeuf bourguignon, rice cake`), each(`vegan`, `mayonnaise, mayo`), each(`maioneza`, `vegana, de post`)),
	Crustaceans: list(`crab apple, crabapple`),
	Molluscs:    list(`scalloped, clamp, clamped, clamping, oyster mushroom`),
	Mustard:     list(`curry leaf, curry leaves, frunze de curry, frunza de curry`),
	Sulphites:   list(`raising$`),
	Nuts:        list(`aluneca, alunece, alunecos, alunecoasa, alunecoase, alune de pamant, nuca de cocos, nuci de cocos`),
	Peanuts:     list(`aluneca, alunece, alunecos, alunecoasa, alunecoase, alune de padure`),
}

// inSteps are phrases that are no food in a step, but may be one in a name. What notInSteps skips anyway isn't here. A choice doesn't matter: no word of them is
// a food.
var inSteps = map[Allergen][]string{
	Gluten: join(list(`
		toasting$, to paste$, into paste$, o pasta$ fina, o pasta$ omogena, o pasta$ groasa,
		ca pesmetul, ca un pesmet, ca de pesmet, aspect de pesmet
	`),
		each(`toast the`, `seeds, nuts, spices, almonds, walnuts, hazelnuts, pecans, cashews, pistachios, pine nuts, sesame, cumin, coriander, fennel`),
		each(`a, the, smooth, thick, fine, coarse, rough, wet, thin, sticky, herb, spice`, `paste$`),
		each(`devine, obtii, obtine, formezi, ca`, `o pasta$`),
		each(`resemble, resembles, resembling, like`, `breadcrumbs, fine breadcrumbs, coarse breadcrumbs`)),
	Milk: join(
		each(`consistency of`, `cream, double cream, single cream, heavy cream, thick cream, sour cream, yogurt, yoghurt`),
		each(`consistenta`, `smantanii, unei smantani, de smantana, iaurtului, unui iaurt, de iaurt`),
		each(`ca, ca o`, `smantana`),
		each(`caramel`, `colour, color, coloured, colored, brown$`),
		each(`golden, amber, culoare, culoare de`, `caramel$`), list(`culoarea caramelului`)),
	Eggs: join(sized(`egg, eggs`, `ou, oului, oualor`), list(`marimea unui ou`)),
	Fish: list(`fish slice$, fish kettle, fish spatula`),
	// "a se răci" is to cool. A noun can't follow these.
	Crustaceans: list(`se raci$, va raci$, vor raci$`),
	Sulphites:   list(`for the sake$`),
	Nuts:        join(nutSized(), list(`nut milk bag`)),
	Peanuts:     nutSized(),
}

func init() {
	for _, a := range All {
		inSteps[a] = append(inSteps[a], tools()...)
	}
	compile()
}

// tools are things to cook with, for every allergen: a "muffin tin" has none of muffin's three. Not what can be food as
// well: "tart case", "cheese board", "coșulețe de biscuiți".
func tools() []string {
	return join(
		each(`muffin, cupcake, brownie, bread, pie, pizza, waffle, omelette`, `tin, tins$, pan, pans$`),
		each(`muffin, cupcake`, `tray, case, cases, liner, paper, cup, cups$, mould, mold`),
		each(`cookie, biscuit, pizza, pastry`, `cutter`),
		each(`pizza`, `stone, steel, peel, oven, wheel`),
		each(`bread, cheese, butter, oyster`, `knife`),
		each(`bread, pasta$, waffle, ice cream`, `machine, maker, iron`),
		each(`pastry`, `brush, bag, blender`),
		each(`forma, forme, formele, tava$, tavi$, tavita`, `de briose, pentru briose, de cozonac, pentru cozonac, de paine, pentru paine, de pizza, pentru pizza`),
		each(`masina de`, `paine, paste$, inghetata`),
		list(`
			cookie sheet, pie dish, cheese cloth, cheese grater, ice cream scoop,
			egg whisk, egg beater, egg timer, milk pan, piatra de pizza, cutit de paine, cutitul de paine, cutit de unt,
			razatoare de branza, razatoarea de branza
		`),
	)
}

// pastes are the "pastă de …" that aren't pasta. Any other counts as pasta ("pastă de casă").
func pastes() []string {
	return join(
		each(`pasta$ de`, `
			tomate, rosii, ardei, bulion, curry, chili, harissa, usturoi, ghimbir, susan, arahide, migdale, alune, fistic, nuci, caju,
			masline, hamsii, ansoa, peste, creveti, ton, somon, ficat, miso, soia, tamarind, cacao, vanilie, trufe, ciuperci,
			wasabi, hrean, mustar, curmale, zahar, avocado, naut, linte, fasole, ceapa, lamaie, vinete, branza, telemea`),
		each(`
			tomato, curry, chili, chilli, miso, shrimp, anchovy, almond, tahini, sesame, garlic, ginger, harissa, tamarind, vanilla, date,
			bean, olive, peanut, truffle, pepper, onion, avocado, chickpea, hazelnut, pistachio, cashew, gochujang, wasabi`, `paste$`))
}

// veganDairy: "vegan" isn't a rule of its own, as in "vegan burgers with feta".
func veganDairy() []string {
	return join(
		each(`vegan`, `butter$, milk$, cheese$, cream$ cheese$, cream$, sour cream$, yogurt, yoghurt, mozzarella, parmesan, feta, chocolate, ice cream$`),
		each(`unt, lapte, iaurt, cascaval, parmezan`, `vegan, de post`),
		each(`branza, smantana, frisca, mozzarella, ciocolata, inghetata, crema de branza`, `vegana, de post`))
}

// plantBases: "de soia, din soia…", as the second list of each.
func plantBases(joins, bases string) string { return strings.Join(each(joins, bases), ", ") }

func nutSized() []string {
	return join(sized(`walnut, hazelnut, almond, peanut, nut`, `nuca, nucii, aluna, alunei, migdala, migdalei`),
		each(`marimea unei`, `nuci, alune, migdale`))
}

// sized: "roll into walnut-sized balls", "bucăți cât o nucă".
func sized(english, romanian string) []string {
	return join(each(english, `sized, size`), each(`size of a, size of an, size of`, english),
		each(`cat o, cat un, cat, marimea`, romanian))
}

// each puts every one of the first list before every one of the second.
func each(firsts, seconds string) []string {
	var phrases []string
	for _, first := range list(firsts) {
		for _, second := range list(seconds) {
			phrases = append(phrases, first+" "+second)
		}
	}
	return phrases
}

func join(lists ...[]string) []string {
	var all []string
	for _, l := range lists {
		all = append(all, l...)
	}
	return all
}

// notInSteps are keywords skipped in steps because they name what the recipe
// itself makes from its ingredients, which are checked on their own:
// "frământă aluatul" of a gluten-free bread, "coace tortul". Things a recipe
// usually buys (biscuiți, înghețată, toast, pizza, omletă) are not here: a
// step naming them warns.
var notInSteps = set(list(`
	aluat, dough, batter$, crumble$, blat, chec$, tort$, tarta$, tarte$, tartei$, tartele$, cake,
	placinta, prajitura, clatita$, clatite$, clatitei$, clatitele$, clatitelor$, crepe$, crepes$, pancake,
	turta, stuffing, roux$, rantas, sandwich, sandvis, sandvici, sendvis, bruschet, loaf$, loaves$, meatloaf,
	meatball, chiftea, chiftele, chiftelut, parjoale, mousse$, pudding, budinca,
	broth, supa de pui, supa de vita, supa de carne, supa de oase, curry,
	salad dressing, vinaigrette, vinegreta,
	wrap$
`)...)

// wholeInSteps match in steps only as they are or with an "s": "until creamy" and "butterfly the chicken" have no
// milk. Longer words that do are keywords of their own ("buttered", "cheesecake").
var wholeInSteps = set("cream", "butter", "cheese", "milk")
