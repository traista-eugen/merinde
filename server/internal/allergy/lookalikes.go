package allergy

// lookAlikes are phrases removed before matching one allergen, because they
// contain a keyword but not the allergen. When a food by that name often has
// the allergen after all, it isn't here: "coconut yogurt" can be a flavour,
// "tăiței de hrișcă" usually have wheat, "frișcă vegetală" milk protein.
var lookAlikes = map[Allergen][]string{
	Gluten: join(notPasta(), flours(), plantPasta(), list(`
		blat de lucru, pitaya, flourless$, breadfruit, spaghetti squash, ginger beer, root beer, bere de ghimbir,
		ginger ale, rice bran, tarate de orez, tarate de psyllium, graunte$, graunti$, grauntele$,
		grauntelor$, goji beri$, gris de porumb, gris de orez, cuscus de porumb, cuscus de conopida, cauliflower couscous,
		sandwich press,

		toasted$, toasting$, toast the seeds, toast the nuts, toast the spices, toast the almonds, toast the walnuts,
		toast the hazelnuts, toast the pecans, toast the cashews, toast the pistachios, toast the pine nuts,
		toast the sesame, toast the cumin, toast the coriander, toast the fennel, toast the mustard seeds,
		toast the pumpkin seeds, toast the sunflower seeds, toast the rice, toast the coconut, toast the quinoa,
		toast the buckwheat, toast the pepper,

		a paste$, the paste$, smooth paste$, thick paste$, fine paste$, coarse paste$, rough paste$, wet paste$,
		thin paste$, loose paste$, sticky paste$, herb paste$, spice paste$, to paste$, into paste$,
		o pasta$, pasta$ omogena, pasta$ fina, pasta$ groasa, pasta$ obtinuta, pasta$ rezultata,

		resemble breadcrumbs, resembles breadcrumbs, resembling breadcrumbs, resemble fine breadcrumbs,
		resembles fine breadcrumbs, resemble coarse breadcrumbs, resembles coarse breadcrumbs, like breadcrumbs,
		like fine breadcrumbs, like coarse breadcrumbs, ca pesmetul, ca un pesmet, ca de pesmet, aspect de pesmet,
		consistency of pancake batter, like pancake batter, pancake batter consistency
	`)),
	Milk: join(plantDairy(), list(`
		coconut cream, bean curd, unt de cacao, cocoa butter, butternut, butter$ bean, butterbean, cream of tartar,
		butter$ lettuce, butterhead, butterfly pea, butterfish, milk thistle, branzino, branzini, black pudding,
		curdle, curdling, blat de pizza, aluat de pizza, sos de pizza, pizza dough, pizza base, pizza crust, pizza sauce,

		apa inghetata, mazare inghetata, fasole inghetata, zmeura inghetata, legume inghetate, fructe inghetate, capsuni inghetate, afine inghetate,
		banana inghetata, banane inghetate, carne inghetata,

		consistency of cream, consistency of double cream, consistency of single cream, consistency of heavy cream,
		consistency of thick cream, consistency of sour cream, consistency of yogurt, consistency of yoghurt,
		consistency of pancake batter, like pancake batter, pancake batter consistency,
		consistenta smantanii, consistenta unei smantani, consistenta de smantana, consistenta iaurtului,
		consistenta unui iaurt, consistenta de iaurt, ca smantana, ca o smantana, ca de smantana,

		caramel colour, caramel color, caramel coloured, caramel colored, caramel brown$, caramel in colour,
		caramel in color, golden caramel$, amber caramel$, culoarea caramelului, culoare caramel$, culoare de caramel$
	`)),
	Eggs: list(`
		boeuf bourguignon, size of an egg, size of eggs, size of a small egg, egg sized, egg size, egg timer, egg shaped,
		cat un ou, marimea unui ou, marimea oului, marimea oualor,
		consistency of pancake batter, like pancake batter, pancake batter consistency
	`),
	Fish:        list(`fish slice$, fish kettle, fish spatula`),
	Crustaceans: list(`crab apple, crabapple, se raci$, a raci$, va raci$, vor raci$`),
	Molluscs:    list(`oyster mushroom, king oyster$, scalloped, clamp, clamped, clamping`),
	Soy:         list(`tamarind`),
	Mustard:     list(`curry leaf, curry leaves, frunze de curry, frunza de curry`),
	Sulphites:   list(`raising$, for the sake$, sake of`),
	Nuts: join(walnutSized(), list(`
		alune de pamant, nuca de cocos, nuci de cocos, nut milk bag, aluneca, alunece, alunecos, alunecoasa, alunecoase
	`)),
	Peanuts: join(walnutSized(), list(`alune de padure, aluneca, alunece, alunecos, alunecoasa, alunecoase`)),
}

func init() {
	// Things to cook with are no food, whichever allergens the word has: a "muffin tin" has none of muffin's three.
	// Nor has a rice cake any of a cake's.
	for _, a := range All {
		lookAlikes[a] = append(lookAlikes[a], tools()...)
	}
	compile()
}

func join(lists ...[]string) []string {
	var all []string
	for _, l := range lists {
		all = append(all, l...)
	}
	return all
}

// notPasta lists the "pastă de …" that isn't pasta. Any other "pastă de"
// counts as pasta ("pastă de casă"), so an unknown paste warns.
func notPasta() []string {
	var phrases []string
	for _, of := range list(`
		tomate, rosii, ardei, bulion, curry, chili, harissa, usturoi, ghimbir, susan, arahide,
		migdale, alune, fistic, nuci, caju, masline, hamsii, ansoa, peste, creveti, ton, somon,
		ficat, miso, soia, tamarind, cacao, vanilie, trufe, ciuperci, wasabi, hrean, mustar,
		curmale, zahar, dinti, condimente, avocado, naut, linte, fasole, ceapa, lamaie, lime, capere, vinete, branza,
		telemea, seminte, floarea soarelui, dovleac, prune, caise, lemongrass, galangal, gochujang
	`) {
		phrases = append(phrases, "pasta$ de "+of, "pastei$ de "+of)
	}
	for _, of := range list(`
		tomato, curry, chili, chilli, miso, shrimp, anchovy, almond, tahini, sesame, garlic,
		ginger, harissa, tamarind, vanilla, date, bean, olive, peanut, truffle, pepper, onion, avocado, chickpea,
		hazelnut, pistachio, cashew, gochujang, wasabi, sugar, lemongrass, achiote, umami
	`) {
		phrases = append(phrases, of+" paste$")
	}
	return phrases
}

// flours are the ones not made from wheat, rye, barley, oats or their kin.
func flours() []string {
	var phrases []string
	for _, of := range list(`
		migdale, porumb, malai, orez, cocos, naut, hrisca, cartofi, tapioca, mei, sorg, quinoa, amarant, manioc, cassava,
		linte, mazare, fasole, soia, castane, in, canepa, psyllium, roscove, banane, teff, susan, alune, nuci, dovleac,
		floarea soarelui, arahide, lupin
	`) {
		for _, made := range []string{"de ", "din "} {
			phrases = append(phrases, "faina "+made+of, "faina integrala "+made+of, "faina alba "+made+of)
		}
	}
	for _, of := range list(`
		almond, corn$, rice, coconut, chickpea, gram, garbanzo, buckwheat, potato, tapioca, millet, sorghum, quinoa, amaranth,
		cassava, manioc, lentil, pea, soy, soya, chestnut, flax, flaxseed, hemp, carob, banana, plantain, teff, hazelnut,
		walnut, peanut, lupin, bean, maize, arrowroot, nut, sesame, tigernut
	`) {
		phrases = append(phrases, of+" flour")
	}
	return phrases
}

// plantPasta is pasta made of rice, corn, pulses or vegetables. Buckwheat pasta often has wheat too, so it warns.
func plantPasta() []string {
	var phrases []string
	for _, of := range list(`orez, porumb, naut, linte, mazare, fasole, quinoa, konjac, dovlecel, dovlecei, cartofi dulci`) {
		for _, what := range list(`taitei, taietei, fidea, paste$, pastele$, pastelor$, spaghete, spaghetti, penne, fusilli, noodles, vermicelli`) {
			phrases = append(phrases, what+" de "+of, what+" din "+of)
		}
	}
	for _, of := range list(`
		rice, corn$, chickpea, lentil, pea, bean, quinoa, konjac, shirataki, kelp, glass, cellophane, mung bean, zucchini, courgette,
		vegetable, sweet potato
	`) {
		for _, what := range list(`noodle, pasta$, spaghetti, vermicelli, penne, fusilli`) {
			phrases = append(phrases, of+" "+what)
		}
	}
	return append(phrases, list(`
		tortilla de porumb, tortilla din porumb, tortilla de malai, corn tortilla, lipie de porumb, lipii de porumb, taitei celofan, taitei de sticla, taitei shirataki
	`)...)
}

// plantDairy is the milk, butter, yogurt and cheese that isn't.
func plantDairy() []string {
	var phrases []string
	add := func(whats, ofs string, say func(what, of string) []string) {
		for _, what := range list(whats) {
			for _, of := range list(ofs) {
				phrases = append(phrases, say(what, of)...)
			}
		}
	}
	ro := func(what, of string) []string { return []string{what + " de " + of, what + " din " + of} }
	en := func(what, of string) []string { return []string{of + " " + what} }
	add(`lapte, lapte praf, lapte condensat, iaurt, smantana, frisca, crema, branza, kefir`,
		`cocos, migdale, soia, ovaz, orez, caju, canepa, mazare`, ro)
	add(`lapte`, `alune, nuci, fistic, macadamia, quinoa, mei, hrisca, spelta, susan, in, arahide`, ro)
	add(`unt`, `arahide, cacao, migdale, cocos, caju, alune, nuci, fistic, macadamia, susan, seminte, floarea soarelui, dovleac, shea, mere, soia`, ro)
	add(`milk$`, `coconut, almond, soy, soya, oat, rice, cashew, hazelnut, hemp, pea, macadamia, pistachio, walnut, nut, flax,
		quinoa, plant, plant based, non dairy, peanut, sesame`, en)
	add(`yogurt, yoghurt`, `soy, soya, oat, cashew, plant based`, en)
	add(`butter$`, `peanut, almond, cashew, hazelnut, pistachio, macadamia, walnut, pecan, nut, seed, sunflower, sunflower seed,
		pumpkin seed, sesame, coconut, shea, apple`, en)
	add(`cream$, cheese$`, `soy, soya, oat, cashew`, en)
	for _, nut := range list(`peanut, almond, cashew, hazelnut, nut`) {
		phrases = append(phrases, "creamy "+nut+" butter$")
	}
	return append(phrases, "lapte vegetal", "iaurt vegetal")
}

// walnutSized: "formează bile de mărimea unei nuci".
func walnutSized() []string {
	var phrases []string
	for _, nut := range list(`nuca, nuci, nucile, nucii, nucilor, aluna, alune, alunei, migdala, migdale`) {
		for _, size := range list(`cat, cat o, marimea, marimea unei`) {
			phrases = append(phrases, size+" "+nut)
		}
	}
	for _, nut := range list(`walnut, hazelnut, almond, peanut, nut`) {
		phrases = append(phrases, nut+" sized", nut+" size", "size of a "+nut, "size of an "+nut, "size of "+nut)
	}
	return phrases
}

func tools() []string {
	var phrases []string
	add := func(firsts, seconds string) {
		for _, first := range list(firsts) {
			for _, second := range list(seconds) {
				phrases = append(phrases, first+" "+second)
			}
		}
	}
	add(`muffin, cupcake, brownie, cake, cookie, bread, biscuit, pie, tart$, pizza, loaf, waffle, pancake, omelette, omelet, egg, pudding`,
		`tin, tins$, tray, pan, pans$, mould, mold, sheet, rack`)
	add(`muffin, cupcake, cake, tart$`, `case, cases, liner, paper, cup, cups$, ring`)
	add(`cookie, biscuit, pizza, pastry, dough, pasta$, noodle, egg, ravioli`, `cutter, wheel, roller, slicer, scoop, press`)
	add(`pizza`, `stone, steel, peel, oven, board`)
	add(`bread, cheese, butter, oyster, cake, pastry`, `knife, board, slicer`)
	add(`bread, pasta$, noodle, waffle, ice cream, yogurt, yoghurt`, `machine, maker, iron`)
	add(`pastry`, `brush, bag, blender, scraper, mat`)
	add(`pie`, `dish, dishes$, plate, weights`)
	add(`tava$, tavi$, tavita, forma, forme, formele, hartie, hartii, cosulete`,
		`de briose, pentru briose, de paine, pentru paine, de pizza, pentru pizza, de cozonac, pentru cozonac, de placinta, de biscuiti, de fursecuri`)
	return append(phrases, list(`
		cheesecloth, cheese cloth, cheese grater, cheese grating, ice cream scoop, butter dish, butter paper, flour sieve, flour sifter,
		milk pan, cling wrap, plastic wrap, stretch wrap, bubble wrap, wrap paper, egg whisk, egg beater,
		masina de paine, masina de paste$, masina de inghetata, piatra de pizza, piatra pentru pizza, feliator de pizza,
		rice cake, cutit de paine, cutit pentru paine, cutit de unt, cutitul de paine, razatoare de branza, razatoarea de branza,
		forma de biscuiti, decupator de biscuiti, forma de fursecuri
	`)...)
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
