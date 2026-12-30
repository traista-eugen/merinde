package allergy

import (
	"slices"
	"strings"
)

// An excuse stops a keyword from warning. There are two kinds, and both are short lists of what we are sure of.
// Anything unusual warns:
//   - "Fără X" and "X-free" (this file) excuse foods of X beside them, when X is a plain name of the allergen and
//     nothing narrows it: "fără lapte", not "fără lapte de vacă" or "fără lapte praf". Nor when it is for someone:
//     "paste (fără gluten pentru Ana)" are normal for the others. "Beside" may have what the food is made of in between:
//     "tăiței din hrișcă fără gluten".
//   - Look-alikes (lookalikes.go) are whole phrases: "lapte de cocos".
//
// A choice in the text cancels both ("paste fără gluten sau normale", "rice noodles or regular"). An excuse never
// reaches another allergen or a tag. "Fără lactoză" excuses nothing: lactose-free milk is milk.

// plainNames are the only X. One word each, so a name of two words ("lapte praf", "tree nuts") excuses nothing.
var plainNames = map[string]Allergen{
	"gluten": Gluten,
	"lapte":  Milk, "lactate": Milk, "milk": Milk, "dairy": Milk,
	"oua": Eggs, "ou": Eggs, "eggs": Eggs, "egg": Eggs,
	"peste": Fish, "fish": Fish,
	"crustacee": Crustaceans, "moluste": Molluscs,
	"arahide": Peanuts, "peanuts": Peanuts, "peanut": Peanuts,
	"nuts": Nuts, "nut": Nuts, "nuci": Nuts,
	"soia": Soy, "soya": Soy, "soy": Soy,
	"telina": Celery, "celery": Celery,
	"mustar": Mustard, "mustard": Mustard,
	"susan": Sesame, "sesame": Sesame,
	"sulfiti": Sulphites, "sulphites": Sulphites, "sulfites": Sulphites,
}

// "nuci" is walnuts, or any nuts: granola "fără nuci" may have almonds. So only the word itself doesn't warn.
const onlyItself = "nuci"

// stillFree name the allergen, but "fără X" excuses them all the same: "făină fără gluten", "dairy-free milk".
var stillFree = set("faina", "flour", "ovaz", "oat", "oats", "cereale", "cereals", "lapte", "milk")

var (
	// stops end what an excuse can reach.
	stops = set(strings.Fields(`
		si and cu with plus in on pe la to into onto over under from for the a an your some of then until while by at
		pentru din dupa pana apoi peste langa intre sub spre un o
	`)...)
	// choices leave open which food it is. "/", "&" and "+" do too (split).
	choices = set(strings.Fields(`
		sau or ori fie either regular normal normala normale normali obisnuit obisnuita obisnuite usual clasic clasica clasice alternativ
	`)...)
	// nameChoices do so in a name. In a step they are about something else: "Do not boil the coconut milk".
	nameChoices = set(strings.Fields(`
		not nu isn aren if daca optional optionala optionale optionally preferably preferabil ideally ideal
	`)...)
	negations = set("not", "nu", "non", "isn", "aren")
	// noFood after "or" or "/" makes it no choice between foods: "for 5 minutes or until thick", "in a pan or wok".
	noFood = set(strings.Fields(`
		until so more less longer overnight twice when almost as to according pana mai cand aproape cat conform dupa
		low medium high mic mediu mare fan gas gaz
		pan pot saucepan skillet wok casserole bowl fork spoon spatula whisk blender mixer processor oven microwave stove
		cratita tigaie tigaia oala ceaun castron bol furculita lingura spatula tel telul blender mixer robot cuptor cuptorul microunde aragaz plita
	`)...)
	littleWords = set("a", "an", "the", "in", "with", "un", "o", "intr", "cu", "la", "pe")
	numbers     = set(strings.Fields(`
		one two three four five six seven eight nine ten doua doi trei patru cinci sase sapte opt noua zece
		cateva cate multe putine few several another about around aproximativ circa inca vreo
	`)...)
	times = set(strings.Fields(`
		second seconds sec minute minutes minut min mins hour hours day days secunde secunda ora ore zi zile times ori
	`)...)
	// glutenOf narrow even gluten: "fără gluten adăugat". Any other word after it only describes the food.
	glutenOf = set("de", "din", "from", "of", "adaugat", "added")
	// withoutGluten are what noodles, bread and the like are made of when it isn't wheat or its kin. Not oats.
	withoutGluten = set(strings.Fields(`
		hrisca orez porumb malai naut linte mazare fasole soia quinoa mei sorg amarant teff tapioca manioc cartof cartofi konjac dovlecel
		migdale cocos castane canepa psyllium
		buckwheat rice corn maize chickpea chickpeas lentil lentils pea peas bean beans soy soya millet sorghum amaranth cassava potato potatoes
		almond almonds coconut chestnut
	`)...)
	flours  = set("faina", "amidon")
	colours = set("red", "green", "yellow", "brown", "black", "white")
)

// near is how many words an excuse reaches in a step. In a name it is all, up to a gap or a stop.
const near = 2

// findChoices marks the words whose name, or sentence of a step, leaves a choice.
func (w *words) findChoices(isStep bool) {
	start, open := 0, false
	end := func(i int) {
		for ; start < i; start++ {
			w.open[start] = open
		}
		open = false
	}
	w.open = make([]bool, len(w.list))
	for i, word := range w.list {
		if isStep && w.gaps[i] == sentence {
			end(i)
		}
		choice := w.gaps[i] == slash || choices[word] || w.negates(i, isStep)
		if isStep {
			choice = choice && !w.isIdiom(i)
		} else {
			choice = choice || nameChoices[word]
		}
		if choice {
			open = true
		}
	}
	end(len(w.list))
}

// negates: "non-vegan butter", "not gluten-free". In a step only right before an excuse, as in "a non-stick pan".
// "Non-dairy milk" is a look-alike.
func (w words) negates(i int, isStep bool) bool {
	next := w.word(i + 1)
	if !negations[w.list[i]] || next == "dairy" && w.word(i+2) != "free" {
		return false
	}
	return !isStep || strings.HasPrefix(next, "vegan") || next == "fara" || plainNames[next] != "" || strings.HasSuffix(next, "free")
}

// isIdiom tells whether the choice at i is no choice between foods in a step. When unsure it is one.
func (w words) isIdiom(i int) bool {
	if w.gaps[i] == slash { // "180°C/gas 4", "la foc mic/mediu"
		return noFood[w.list[i]]
	}
	before, next := w.word(i-1), w.word(i+1)
	switch w.list[i] {
	case "ori": // "de două ori"
		return isNumber(before)
	case "fie": // "trebuie să fie", "să nu fie"
		return before == "sa" || w.word(i-2) == "sa"
	case "usual": // "as usual"
		return before == "as"
	case "normal", "obisnuit": // "în mod normal"
		return before == "mod"
	case "regular":
		return next == "intervals"
	case "or", "sau":
		if (next == "" || next == "peste") && w.word(i+2) == "noapte" {
			return true
		}
		at := i + 1
		for at < i+3 && littleWords[w.word(at)] { // "sau într-o tigaie"
			at++
		}
		if noFood[w.word(at)] {
			return true
		}
		if next == "de" { // "o dată sau de două ori"
			return isNumber(w.word(i+2)) && times[w.word(i+3)]
		}
		// "3 or 4", "or 10 minutes". Not "or 200 ml".
		return isNumber(next) && (isNumber(before) || times[w.word(i+2)])
	}
	return false
}

func isNumber(word string) bool {
	return numbers[word] || word != "" && word[0] >= '0' && word[0] <= '9'
}

// word is the one at i, or "" outside the text.
func (w words) word(i int) string {
	if i < 0 || i >= len(w.list) {
		return ""
	}
	return w.list[i]
}

// isForSomeone: "fără gluten pentru Ana". In a name any "pentru" counts, as nobody can tell who or what it is for. In a
// step it can be a time: "for 8 minutes".
func (w words) isForSomeone(after int, isStep bool) bool {
	if isStep {
		return (w.word(after) == "pentru" || w.word(after) == "for") && !isNumber(w.word(after+1))
	}
	return slices.Contains(w.list, "pentru") || slices.Contains(w.list, "for")
}

// findFree fills in own and free.
func (w *words) findFree(isStep bool) {
	w.own, w.free = make([]allergens, len(w.list)), make([]allergens, len(w.list))
	for i, word := range w.list {
		if w.open[i] {
			continue
		}
		switch {
		case word == "fara" || word == "without" || word == "free" && (w.next(i, "from") || w.next(i, "of")):
			x := i + 1
			if word == "free" {
				x++
			}
			if x >= len(w.list) || w.gaps[x] != noGap || plainNames[w.list[x]] == "" || w.narrowedAfter(x) || w.isForSomeone(x+1, isStep) {
				continue
			}
			// In a step "without milk" may well be an order: "beat the butter without milk". "Without gluten" isn't.
			w.excuse(x, w.back(i, isStep, w.list[x] == "gluten"), !isStep || w.list[x] == "gluten")
		case word == "free" && i > 0 && w.gaps[i] == noGap && !w.next(i, "range"):
			if plainNames[w.list[i-1]] == "" || w.narrowedBefore(i-1, isStep) || w.isForSomeone(i+1, isStep) {
				continue
			}
			beside := w.ahead(i+1, isStep)
			if beside == nil && !isStep { // "pasta, gluten-free"
				beside = w.back(i-1, false, w.list[i-1] == "gluten")
			}
			w.excuse(i-1, beside, true)
		case plainNames[strings.TrimSuffix(word, "free")] != "" && strings.HasSuffix(word, "free") && !w.isForSomeone(i+1, isStep): // "glutenfree"
			w.excuse(i, w.ahead(i+1, isStep), true)
		}
	}
}

func (w words) next(i int, word string) bool {
	return i+1 < len(w.list) && w.gaps[i+1] == noGap && w.list[i+1] == word
}

// narrowedAfter: "fără lapte praf", "fără ouă crude".
func (w words) narrowedAfter(x int) bool {
	if x+1 == len(w.list) || w.gaps[x+1] != noGap {
		return false
	}
	after := w.list[x+1]
	if w.list[x] == "gluten" {
		return glutenOf[after] && !w.isMadeOf(x+1) // "tăiței fără gluten din hrișcă"
	}
	return after != "si" && after != "and" && after != "cu" && after != "with"
}

// narrowedBefore: "cow milk free". A step may begin with a verb: "Add dairy-free yogurt".
func (w words) narrowedBefore(x int, isStep bool) bool {
	return w.list[x] != "gluten" && x > 0 && w.gaps[x] == noGap && !stops[w.list[x-1]] &&
		!(isStep && (x == 1 || w.gaps[x-1] == sentence))
}

// back lists the words before i, up to a gap or a stop. Right before i a gap may stand: "paste (fără gluten)". For
// gluten it goes on over what the food is made of: "tăiței din hrișcă fără gluten". In a step just to the word before
// that: "pâinea alături de orez fără gluten" is any bread.
func (w words) back(i int, isStep, gluten bool) (all []int) {
	if isStep && w.gaps[i] != noGap {
		return nil
	}
	left := near
	for i--; i >= 0; i-- {
		if gluten && w.isMadeOf(i) {
			left = 1
		} else if stops[w.list[i]] || isStep && left == 0 {
			break
		} else {
			left--
		}
		all = append(all, i)
		if w.gaps[i] != noGap {
			break
		}
	}
	return all
}

// isMadeOf tells whether "din hrișcă", "de linte", "din făină de orez" or "made from red lentils" begins at i.
func (w words) isMadeOf(i int) bool {
	switch w.word(i) {
	case "made":
		return (w.next(i, "from") || w.next(i, "of")) && w.isMadeOf(i+1)
	case "of":
		if w.word(i-1) != "made" {
			return false
		}
	case "de", "din", "from":
	default:
		return false
	}
	of := i + 1
	if flours[w.word(of)] {
		if of++; w.word(of) == "integrala" {
			of++
		}
		return (w.word(of) == "de" || w.word(of) == "din") && withoutGluten[w.word(of+1)]
	}
	if colours[w.word(of)] {
		of++
	}
	return withoutGluten[w.word(of)]
}

// ahead lists the words from i on, up to a gap or a stop.
func (w words) ahead(i int, isStep bool) (all []int) {
	for ; i < len(w.list) && w.gaps[i] == noGap && !stops[w.list[i]] && !(isStep && len(all) == near); i++ {
		all = append(all, i)
	}
	return all
}

// excuse: the name at x doesn't warn, and if reaches the foods beside it don't either.
func (w *words) excuse(x int, beside []int, reaches bool) {
	name := w.list[x]
	if plainNames[name] == "" {
		name = strings.TrimSuffix(name, "free")
	}
	bit := bits[plainNames[name]]
	w.own[x] |= bit
	if !reaches || name == onlyItself {
		return
	}
	for _, i := range beside {
		w.free[i] |= bit
	}
}

// IsWithout tells whether the name would warn for the allergen if it weren't for an excuse: "paste fără gluten",
// "lapte de cocos".
func IsWithout(name string, a Allergen) bool {
	w := readName(name)
	if len(allergenWords(w, a, false, false)) > 0 {
		return false
	}
	w.literal = true
	return len(allergenWords(w, a, false, false)) > 0
}
