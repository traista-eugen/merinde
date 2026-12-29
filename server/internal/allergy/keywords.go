package allergy

import "strings"

// Keywords are matched word by word against the text, after lower-casing and
// removing diacritics, so "smântână", "smantana" and "SMÂNTÂNĂ" are the same.
//   - A keyword word of 4 or more letters matches longer words that start with
//     it ("nuci" → "nucile"). If it ends in a vowel it also matches the other
//     Romanian forms of the word: the final vowel is dropped and one of
//     endings must follow ("chifla" → "chifle", "chiflei"; "peste" → "pesti",
//     "pestelui", but not "pesto").
//   - A word of up to 3 letters, or one ending in "$", matches only itself and
//     its articled forms ("ton" → "tonul"; "unt" ≠ "untura", "pasta$" ≠
//     "pastai", "crap$" ≠ "crapa").
//
// "alune" alone is often peanuts in Romanian, so it counts as both peanuts and
// tree nuts unless the name says which ("de pământ", "de pădure").
var foodWords = map[Allergen][]string{
	Gluten: list(`
		ale$, pies$, burger bun, hamburger bun, hot dog bun, rolls$, crumble$, batter$, gravy, roux$, rantas, tartlet,
		tart shell, tart case, stuffing, corn cu, oatmilk, buns$, wrap$, wraps$, croasant, saleu, sticksuri, pasca,
		lavas, cus cus, berii$, berilor$, phyllo, filo$, crumpet, panini, matzo, painisoara, piine, branzoaica, pite$,
		pitei$, pitele$, vafa, vafe, colac, langos, papanas, piscot, arpacas, briosa, brioche, musli, muesli, granola,
		oatmeal, porridge, bagel, muffin, brownie, cupcake, scone, donut, doughnut, waffle, pretzel, bretzel, naan,
		chapati, ciabatta, focaccia, strudel, merdenea, pogace, saratele, cornulete, fursec, turta, ecler, savarina,
		amandina, tiramisu, cheesecake, quiche, friganele, baclava, baklava, tagliatele, taietei, rigatoni, farfalle,
		farfale, linguine, fettuccine, fetucine, pappardelle, orecchiette, conchiglie, cannelloni, caneloni, bucatini,
		capellini, vermicelli, ditalini, rotini, tortiglioni, maccheroni, udon, ramen, wonton, dumpling, gyoza, pierogi,
		coltunasi, pelmeni, galusca, galuste, freekeh, farro, einkorn, triticale, tarate, bors$, cvas$, kvass, tempura,
		snitel, schnitzel, pane$, nuggets, cereal, teriyaki, hoisin, faina, flour, grau, wheat, paine, bread, chifla,
		cornuri$, franzela, bagheta, baguette, lipie, pita, covrig, grisine, toast, crutoane, crouton, pesmet,
		breadcrumbs, panko, paste$, pasta$, pastele$, pastelor$, spaghete, spaghetti, macaroane, macaroni, penne,
		fusilli, tagliatelle, lasagna, lasagne, taitei, fidea, noodle, ravioli, tortellini, gnocchi, cuscus, couscous,
		bulgur, gris, semolina, orz, orzo, barley, secara, rye, ovaz, oat, oats, spelta, spelt, alac, kamut, malt, bere,
		beer, seitan, aluat, dough, foietaj, pastry, blat, tortilla, biscuit, cookie, cracker, cozonac, pandispan,
		napolitane, clatita$, clatite$, clatitei$, clatitele$, clatitelor$, pancake, pizza, placinta, prajitura, chec$,
		tort$, tarta$, tarte$, tartei$, tartele$, cake, pie, gogoasa, gogosi, croissant, sos de soia, soy sauce, beri$,
		berile$, lager$, stout$, pilsner, sandwich, sandvis, sandvici, sendvis, wholemeal, wholewheat, durum, graham$,
		digestive, stixuri, bageta, pateuri$, pateurile$, pateurilor$, patiserie, franzel, jimbla, jemla, chiflut,
		cornulet, merdene, sesame bun, brioche bun, soft bun, toasted bun, steamed bun, bao$, milk bun, potato bun,
		bread bun, slider bun, crepe$, crepes$, blini, blinis, burek, borek, yufka, spanakopita, cataif, kataif, kadaif,
		saralie, saralii, poale in brau, poalen brau, minciunele, scoverg, alivenci, alivanca, mucenici, coliva, blat de
		tort, eclair, profiterol, choux, madeleine, savoiardi, ladyfinger, lady finger, yorkshire pudding, popover,
		meatloaf, meatball, chiftea, chiftele, chiftelut, parjoale, hamburger, cheeseburger, hot dog$, burrito,
		quesadilla, empanada, samosa, spring roll, bruschet, crostini, tabbouleh, tabouli, tabule, fattoush, loaf$,
		loaves$, rusk, corn flakes, cornflakes, fulgi de porumb, black pudding, demi glace, besamel, bechamel, white
		sauce, sos alb, oyster sauce, sos de stridii, ponzu, marmite, vegemite, yeast extract, extract de drojdie,
		surimi, crab stick, betisoare de crab, batoane de crab, fish finger, fish stick, crochete de peste, gefilte,
		caesar salad, salata caesar, ferrero, bakewell, linzer, muhammara, emmer
	`),
	Crustaceans: list(`
		paella, bisque, belacan, sos xo, xo sauce, shellfish, krill, crawfish, gamba, gamber, crevete, shrimp, prawn,
		homar, lobster, crab, rac, raci$, racii$, racilor$, crayfish, langusta, langustine, langoustine, scampi, fructe
		de mare, seafood, camaron, gambero, ecrevisse, trassi, terasi, bouillabaisse, jambalaya, gumbo, laksa, tom yum,
		kimchi, thai curry, red curry paste, green curry paste
	`),
	Eggs: list(`
		chec$, salata de boeuf, boeuf, papara, custard, crema de zahar ars, zahar ars, flan$, brulee, macaron$,
		macarons$, pavlova, bearnaise, remoulade, eggnog, lapte de pasare, gogoasa, gogosi, yolk, ochiuri, hollandaise,
		sos olandez, sos tartar, tartar sauce, frittata, quiche, tiramisu, cozonac, briosa, brioche, pandispan, piscot,
		papanas, clatita$, clatite$, clatitei$, clatitele$, clatitelor$, ecler, friganele, carbonara, french toast, sos
		caesar, caesar dressing, ou, oua, oul, ouale, oualor, oului, egg, eggs, albus, galbenus, maioneza, mayonnaise,
		mayo, bezea, bezele, meringue, omleta, omelet, aioli, scrob$, eggwhite, eggwash, merengue, ladyfinger, lady
		finger, savoiardi, blat de tort, eclair, profiterol, choux, madeleine, yorkshire pudding, popover, crepe$,
		crepes$, blini, blinis, pancake, waffle, vafa, vafe, muffin, cupcake, brownie, donut, doughnut, cake, tort$,
		prajitura, snitel, schnitzel, meatloaf, meatball, chiftea, chiftele, chiftelut, parjoale, minciunele, poale in
		brau, poalen brau, alivenci, alivanca, pasca, branzoaica, nougat, nuga$, turron, macaroon, frangipan, bakewell,
		zabaglione, zabaione, sabayon, sabaion, lemon curd, creme caramel, creme patissiere, creme anglaise, crema de
		vanilie, crema patiser, pastry cream, souffle, sufleu, mousse$, shakshuka, shakshouka, thousand island, ranch$,
		coleslaw, caesar salad, salata caesar, nicoise, pad thai, surimi, crab stick, betisoare de crab, batoane de
		crab, ravioli, tortellini, gefilte
	`),
	Fish: list(`
		toni$, guvizi, novac, lufar, cega$, taramo, sprat, flounder, crab stick, betisoare de crab, batoane de crab,
		sushi, sashimi, bacalao, rollmops, turbot, bream$, storceag, plachie, anchov, swordfish, catfish, monkfish,
		whitefish, sole$, plaice, perch$, pike$, eel, anghila, sturgeon, tarama, bottarga, nuoc mam, dashi, bonito,
		katsuobushi, lostrita, lipan, mreana, babusca, rosioara, oblete, lavrac, barbun, gingirica, rizeafca, eglefin,
		limba de mare, merlan, rechin, shark, mahi, kipper, roe, lox$, gravlax, snapper, bass$, grouper, sos caesar,
		caesar dressing, peste, fish, ton, tuna, somon, salmon, cod, macrou, mackerel, hering, herring, sardine,
		sardina, sardea, sardele, anchois, ansoa, hamsii, sprot, scrumbie, stavrid, merluciu, hec, pangasius, tilapia,
		stiuca, calcan, cambula, chefal, guvid, caras$, platica, somn$, sturion, nisetru, morun, pastruga, zargan, lup
		de mare, sea bass, sea bream, hake, pollock, haddock, halibut, surimi, batog, anchovy, anchovies, pastrav,
		trout, crap$, crapi$, carp$, salau, dorada, biban, icre, caviar, worcester, carasi$, carasii$, carasilor$,
		crapii$, crapilor$, somni$, somnii$, somnilor$, tonii$, tonilor$, cegi$, cege$, cegii$, cegilor$, salai$,
		salaii$, salailor$, mrene, babuste, bacaliar, panga$, basa$, swai, zander, mullet, whiting, pilchard, branzino,
		branzini, orata, merluza, merlucid, avat$, scobar, caracuda, sanger$, cosas$, fitofag, whitebait, saithe, coley,
		skate$, smelt$, arctic char, john dory, barramundi, barracuda, marlin, gurnard, matjes, seabass, seabream,
		codfish, tobiko, masago, ikura, hondashi, nam pla, nuoc cham, garum, pescaresc, pescareasc, tapenade,
		puttanesca, nicoise, kimchi, tom yum, pad thai, laksa, ponzu, furikake, ceviche, bouillabaisse, caesar salad,
		salata caesar
	`),
	Peanuts: list(`
		satay, groundnut, arahide, arahida, alune, peanut, monkey nut, mixed nuts, nut mix, mix de nuci, trail mix, nut
		butter, pad thai, kung pao, gado gado
	`),
	Soy: list(`
		soiei$, doenjang, bean sprout, soymilk, soy bean, boabe de soia, bean curd, kecap, gochujang, lecitina,
		lecithin, soybean, tamari$, teriyaki, shoyu, natto, hoisin, soia, soya, soy, tofu, edamame, miso, tempeh, tvp,
		textured vegetable, vegetala texturata, vegetale texturate, ponzu, yuba, okara, tempe$, ketjap, doubanjiang,
		black bean sauce, sos de fasole neagra, ssamjang, bulgogi, oyster sauce, sos de stridii, nutella, surimi
	`),
	Milk: list(`
		ciocolata, chocolate, crema de vanilie, latte$, curd, half and half, mozzarel, mozarel, urdei$, ciocolata alba,
		white chocolate, caramel$, caramele$, caramels$, caramela$, caramelei$, caramelele$, caramelelor$, toffee,
		fudge, ganache, manchego, monterey jack, queso, kashkaval, lassi, smintina, brinz, milk protein, proteina din
		lapte, proteine din lapte, svaiter, brie$, camembert, roquefort, dorblu, stilton, gruyere, provolone, pecorino,
		parmigiano, reggiano, grana padano, creme fraiche, fraiche, zara$, zarei$, jintita, edam$, paneer, quark$, skyr,
		labneh, dulce de leche, gelato, custard, budinca, pudding, cazeina, casein, philadelphia, caimac, kaymak,
		alfredo, ranch$, tzatziki, cozonac, briosa, brioche, papanas, clatita$, clatite$, clatitei$, clatitele$,
		clatitelor$, ecler, tiramisu, quiche, carbonara, friganele, lapte, milk, unt, untul, butter, smantana, cream,
		frisca, branz, cheese, telemea, telemelei, cascaval, urda, cas, iaurt, yogurt, yoghurt, kefir, chefir, sana$,
		mozzarella, parmezan, parmesan, ricotta, mascarpone, feta, cheddar, gouda, emmental, gorgonzola, burrata,
		halloumi, zer, whey, ghee, lactoza, lactose, lactate, cottage, pesto$, besamel, bechamel, inghetata, emmenthal,
		emental, ayran, airan, havarti, asiago, fontina, stracciatella, stracchino, crema de zahar ars, zahar ars,
		brulee, creme caramel, creme patissiere, creme anglaise, crema patiser, lemon curd, nutella, finetti, ferrero,
		pralina, praline, crema de gatit, crema pentru gatit, telemele, urde$, fristi, haloumi, halumi, ricota,
		mascarpon, burduf, nasal$, taleggio, scamorza, caciocavallo, bocconcini, limburger, edamer, maasdam, leerdammer,
		tilsit, raclette, reblochon, munster, appenzeller, comte$, jarlsberg, boursin, chevre, danablu, colby, pepper
		jack, oaxaca, cotija, wensleydale, cambozola, saint agur, neufchatel, petit suisse, fromage, fondue, cappuccino,
		macchiato, butterscotch, buttered, buttery$, buttercream, creamer, cheesecake, cheeseburger, cheesy$, milkshake,
		leche$, cajeta, panna cotta, raita, korma, panir$, kulfi, labne$, beurre, cazein, bulz$, balmos, hollandaise, sos
		olandez, bearnaise, white sauce, sos alb, pizza, quesadilla, spanakopita, crepe$, crepes$, blini, blinis,
		pancake, waffle, vafa, vafe, muffin, cupcake, brownie, donut, doughnut, cake, tort$, prajitura, blat de tort,
		eclair, profiterol, choux, madeleine, yorkshire pudding, popover, poale in brau, poalen brau, alivenci,
		alivanca, pasca, branzoaica, souffle, sufleu, mousse$, tres leches, frangipan, caesar salad, salata caesar,
		puding$, covasit
	`),
	Nuts: list(`
		macaron$, macarons$, financier, orgeat, fructe cu coaja lemnoasa, anacard, nougat, nuga$, baclava, baklava,
		amaretti, amaretto, frangipane, nuca, nuci, walnut, migdale, migdala, almond, alune, hazelnut, caju, cashew,
		fistic, pistachio, pecan, macadamia, nut, nuts, coaja lemnoasa, praline, marzipan, martipan, gianduja, nutella,
		krokant, filbert, cobnut, noisette, almondine, pekan, cajou, kaju, pistacchio, pistache, frangipan, bakewell,
		linzer, ferrero, finetti, cataif, kataif, kadaif, saralie, saralii, mucenici, coliva, cozonac, pesto$, romesco,
		dukkah, muhammara, korma, macaroon, turron, trail mix, granola, musli, muesli, waldorf
	`),
	Celery: list(`
		vegeta$, delikat, cub de legume, cub de supa, stock$, stock cube, vegetable stock, supa de legume, bouillon,
		telina, celery, celeriac, zarzavat, baza pentru supa, baza de supa, baza de ciorba, baza pentru ciorba,
		concentrat de supa, supa instant, supa la plic, supa de pui, supa de vita, supa de carne, supa de oase, broth,
		consomme, fond de legume, fond de pui, fond de vita, fond de carne, knorr, maggi, legume de supa, legume pentru
		supa, radacinoase, mirepoix, soffritto, sofrito, bolognese, bolognez, waldorf, demi glace, marmite, old bay,
		stock pot
	`),
	Mustard: list(`
		ketchup, sos barbecue, barbecue sauce, bbq, piccalilli, salad dressing, maioneza, mayonnaise, mayo, vinaigrette,
		vinegreta, curry, mustar, mustard, dijon, remoulade, sos tartar, tartar sauce, coleslaw, curry paste, curry powder, pasta de curry, praf de curry, panch phoron, wasabi,
		colman, old bay
	`),
	Sesame: list(`
		falafel, gomashio, seminte de susan, sesame seed, ganoush, ghanoush, dukkah, simit, halvita, hummus, humus,
		halva, gomasio, zaatar, za atar, furikake, susan, sesame, tahini, tahina, tahin, sesam, hommus, houmous,
		shichimi, togarashi, everything bagel
	`),
	Sulphites: list(`
		curmale, dates$, capere, capers, hrean, horseradish, mirin, fulgi de cartofi, prune uscate, prunes$, smochine
		uscate, dried fig, dried figs, caise deshidratate, fructe confiate, fructe deshidratate, dried cranberr,
		merisoare, otet, vinegar, spumant, coniac, brandy, must de struguri, balsamic, sampanie, champagne, prosecco,
		cidru, cider, stafide, raisin, sultana, fructe uscate, dried fruit, caise uscate, dried apricot, vermut,
		vermouth, sherry, marsala, vin, vinul, wine, sulfiti, sulfites, sulphites, metabisulfit, dioxid de sulf, sulphur
		dioxide, porto$, port wine, rosewine, sangria, chardonnay, merlot, cabernet, sauvignon, pinot, riesling,
		feteasca, tamaioasa, busuioaca, cotnari, murfatlar, chianti, rioja, madeira$, lambrusco, cava$, cremant, sake$,
		cognac, prune deshidratate, smochine deshidratate, mere uscate, pere uscate, cirese uscate, ananas uscat, mango
		uscat, papaya uscata, rosii uscate, sun dried tomato, sundried tomato, dried mango, dried apple, dried pear,
		dried pineapple, dried cherr, dried papaya, dried prune, candied fruit, candied peel, mixed peel, glace cherr,
		maraschino, bottled lemon, potato flakes, instant mash, piure instant, wasabi, demi glace, fruct uscat
	`),
	Lupin: list(`
		lupin, lupine
	`),
	Molluscs: list(`
		paella, sos xo, xo sauce, calmar, rapan, escargot, abalone, cockle, whelk, saint jacques, st jacques, midii,
		mussel, mussels, scoica, clam, clams, stridii, stridie, midie, oyster, oysters, calamar, calamari, squid,
		caracatita, octopus, sepie, cuttlefish, melc, snail, shellfish, scallop, vongole, fructe de mare, seafood,
		octopi, polpo$, pulpo$, cozze, coquille, conch, limpet, periwinkle, geoduck, bouillabaisse
	`),
}

// namingWords are the keywords that name the allergen itself: its own foods
// ("lapte", "ou", "grâu", "pește", "alune"), besides the EU codes and
// allergyNames. Every other keyword is a food that contains the allergen or
// usually does ("brânză", "chocolate", "clătite"). The difference matters only
// for a member's allergy text: a naming word fully accounts for the allergy,
// while "chocolate" adds milk and is also kept as an allergy of its own,
// matched by its own word and reported as unchecked. When unsure, a keyword
// stays out of this list: over-reporting is the safe side.
var namingWords = map[Allergen][]string{
	Gluten: list(`
		grau, wheat, faina, flour, orz, barley, secara, rye, ovaz, oat, oats, spelta, spelt, alac,
		kamut
	`),
	Crustaceans: list(`
		crevete, shrimp, prawn, homar, lobster, crab, rac, raci$, racii$, racilor$, crayfish,
		crawfish, langustine, langoustine, langusta, scampi, krill
	`),
	Eggs: list(`
		ou, oua, oul, ouale, oualor, oului, egg, eggs, albus, galbenus, yolk
	`),
	Fish: list(`
		peste, fish, ton, toni$, tuna, somon, salmon, cod, macrou, mackerel, hering, herring, sardine,
		sardina, sardea, sardele, anchois, ansoa, anchov, hamsii, pastrav, trout, crap$, crapi$,
		carp$, salau, dorada, biban, sprot, sprat, scrumbie, stavrid, merluciu, hec, pangasius,
		tilapia, stiuca, calcan
	`),
	Peanuts: list(`
		arahide, arahida, alune, peanut, groundnut
	`),
	Soy: list(`
		soia, soya, soy, soybean, soy bean, boabe de soia, soiei$, edamame
	`),
	Milk: list(`
		lapte, milk, lactoza, lactose, milk protein, proteina din lapte, proteine din lapte, cazeina,
		casein, zer, whey
	`),
	Nuts: list(`
		nuca, nuci, walnut, migdale, migdala, almond, alune, hazelnut, caju, cashew, fistic,
		pistachio, pecan, macadamia, nut, nuts, anacard, coaja lemnoasa, fructe cu coaja lemnoasa
	`),
	Celery: list(`
		telina, celery, celeriac
	`),
	Mustard: list(`
		mustar, mustard
	`),
	Sesame: list(`
		susan, sesame, seminte de susan, sesame seed
	`),
	Sulphites: list(`
		sulfiti, sulfites, sulphites, metabisulfit, dioxid de sulf, sulphur dioxide
	`),
	Lupin: list(`
		lupin, lupine
	`),
	Molluscs: list(`
		midii, midie, mussel, mussels, scoica, clam, clams, stridii, stridie, oyster, oysters,
		calamar, calamari, calmar, squid, caracatita, octopus, sepie, cuttlefish, melc, snail, scallop
	`),
}

// list splits a comma-separated list. Line breaks count as spaces.
func list(text string) []string {
	parts := strings.Split(text, ",")
	for i := range parts {
		parts[i] = strings.Join(strings.Fields(parts[i]), " ")
	}
	return parts
}
