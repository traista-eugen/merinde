package allergy

import (
	"slices"
	"strings"
)

// "Fără X", "X-free" and "vegan" excuse some keywords of X, and only:
//   - in that ingredient, or beside it in a step: up to a comma or a word such as "cu", "și", "with", "the";
//   - of that allergen: "unt vegan de migdale" is still nuts;
//   - foods that usually contain it. A word for the allergen itself stays ("gluten-free wheat starch"), but for those
//     in stillFree.
//
// The model's tags are never excused, and neither is anything when the text leaves a choice ("fără gluten sau
// normale", "gluten-free if needed"). "Fără lactoză" excuses nothing: lactose-free milk is milk.

// freeWord is what may come after "fără" or before "-free".
type freeWord struct {
	words []string
	own   allergens // what the word itself stops pointing to
	free  allergens // what the food beside it is free from
}

var freeWords = func() []freeWord {
	var all []freeWord
	add := func(own, free allergens, texts string) {
		for _, text := range list(texts) {
			all = append(all, freeWord{strings.Split(text, " "), own, free})
		}
	}
	same := func(texts string, of ...Allergen) {
		var set allergens
		for _, a := range of {
			set |= bits[a]
		}
		add(set, set, texts)
	}
	same("gluten", Gluten)
	same("produse lactate, lactate, lapte de vaca, lapte, dairy, cow milk, milk", Milk)
	same("oua, ou, eggs, egg", Eggs)
	same("peste, fish", Fish)
	same("crustacee, crustaceans", Crustaceans)
	same("moluste, molluscs", Molluscs)
	same("fructe de mare, shellfish, seafood", Crustaceans, Molluscs)
	same("arahide, peanuts, peanut", Peanuts)
	same("tree nuts, tree nut, nuts, nut", Nuts)
	same("soia, soya, soy", Soy)
	same("telina, celery", Celery)
	same("mustar, mustard", Mustard)
	same("susan, sesame", Sesame)
	same("sulfiti, sulphites, sulphite, sulfites, sulfite", Sulphites)
	// Walnuts, or any nuts? Granola "fără nuci" may have almonds.
	add(bits[Nuts], 0, "nuci")
	add(bits[Nuts]|bits[Peanuts], 0, "alune")
	// Nothing is excused, but the list goes on: "fără zahăr și gluten".
	add(0, 0, "lactoza, lactose, grau, wheat, zahar, sugar, sare, salt, grasimi, fat, carne, meat, alcool, alcohol, drojdie, yeast")
	return all
}()

// stillFree are words for the allergen that "fără X" excuses all the same.
var stillFree = set(list(`
	faina, flour, ovaz, oat, oats, cereale, cereals, lapte, milk, lactate, dairy, lactoza, lactose
`)...)

var (
	// notFoods can only be the first of a list in "gluten and dairy free". "Milk and gluten-free flour" has milk.
	notFoods = set("gluten", "dairy", "lactose")
	vegans   = set("vegan", "vegana", "vegane", "vegani", "veganul")
	// choices leave open whether the food is free of it.
	choices = set(
		"or", "sau", "ori", "not", "nu", "non", "isn", "aren", "if", "daca", "optional", "optionala", "optionale", "optionally",
		"preferably", "preferabil", "ideally", "ideal", "maybe", "poate", "almost", "aproape", "regular", "normal", "normala", "normale",
	)
	// fillers say nothing about which food is meant: "pasta (certified gluten-free)".
	fillers = set(
		"certified", "certificat", "certificata", "certificate", "bio", "organic", "de", "blend", "mix", "mixture", "amestec",
		"brand", "variety", "kind", "100",
	)
	nameStops = set("si", "and", "cu", "with", "plus", "in", "on", "pe", "la", "sau", "or")
	stepStops = set(strings.Fields(`
		si and cu with plus in on pe la sau or to into onto over under from for the a an your some of then until while by at
		pentru din dupa pana apoi peste langa intre sub spre un o
	`)...)
)

const (
	farChoice = 3 // in a step, how near a choice counts
	farFood   = 4 // in a step, how near the food must be
)

// freeWordsAt reads "gluten" from word i on. Longer lists only where they can't mean anything else: after "fără"
// with "sau" ("fără gluten și lapte" may well have milk), and before "free" after a word that isn't a food.
func (w words) freeWordsAt(i int, beforeFree bool) (end int, found []freeWordAt) {
	end = i
	for i < len(w.list) {
		at := slices.IndexFunc(freeWords, func(f freeWord) bool {
			return i+len(f.words) <= len(w.list) && slices.Equal(f.words, w.list[i:i+len(f.words)])
		})
		if at < 0 {
			return end, found
		}
		found = append(found, freeWordAt{freeWords[at], i})
		end = i + len(freeWords[at].words)
		if i = end; i == len(w.list) {
			break
		}
		switch next := w.list[i]; {
		case !beforeFree && (next == "or" || next == "sau" || next == "ori" || next == "nor" || next == "nici"),
			beforeFree && notFoods[w.list[end-1]] && (next == "and" || next == "or"):
			i++
		case beforeFree && notFoods[w.list[end-1]] && w.gaps[i] == comma:
		default:
			return end, found
		}
	}
	return end, found
}

type freeWordAt struct {
	freeWord
	at int
}

// freeFrom fills in own and free.
func (w *words) freeFrom(isStep bool) {
	for i := 0; i < len(w.list); i++ {
		start, end := i, 0
		var found []freeWordAt
		is := func(at int, word string) bool { return at < len(w.list) && w.list[at] == word && w.gaps[at] == noGap }
		switch word := w.list[i]; {
		case word == "":
		case vegans[word], word == "de" && is(i+1, "post"): // "de post": for a fast, so without milk and eggs
			end = i + 1
			if word == "de" {
				end++
			}
			found = []freeWordAt{{freeWord{free: bits[Milk] | bits[Eggs]}, i}}
		case word == "fara" || word == "without" || word == "no" || word == "zero":
			end, found = w.freeWordsAt(i+1, false)
		case word == "free" && (is(i+1, "from") || is(i+1, "of")):
			end, found = w.freeWordsAt(i+2, false)
		case strings.HasSuffix(word, "free") && len(word) > len("free"): // "glutenfree"
			one := words{list: []string{strings.TrimSuffix(word, "free")}, gaps: []gap{noGap}}
			if _, found = one.freeWordsAt(0, true); found != nil {
				found[0].at, end = i, i+1
			}
		default:
			if end, found = w.freeWordsAt(i, true); found == nil || !is(end, "free") || is(end+1, "range") {
				continue
			}
			end++
		}
		if found == nil {
			continue
		}
		w.excuse(start, end, found, isStep)
		i = end - 1
	}
}

// excuse applies the phrase from start to end.
func (w *words) excuse(start, end int, found []freeWordAt, isStep bool) {
	from, to, stops := 0, len(w.list), nameStops
	if isStep {
		from, to, stops = max(0, start-farChoice), min(len(w.list), end+farChoice), stepStops
	}
	for i := from; i < to; i++ {
		if (i < start || i >= end) && choices[w.list[i]] {
			return
		}
	}
	if w.own == nil {
		w.own, w.free = make([]allergens, len(w.list)), make([]allergens, len(w.list))
	}
	var free allergens
	for _, f := range found {
		free |= f.free
		for i := range max(1, len(f.words)) {
			w.own[f.at+i] |= f.own
		}
	}
	// The words beside it, back and forward.
	run := func(i, step int) (all []int) {
		for ; i >= 0 && i < len(w.list) && !stops[w.list[i]]; i += step {
			all = append(all, i)
			next := i
			if step > 0 {
				next = i + 1
			}
			if isStep && len(all) == farFood || next < len(w.gaps) && w.gaps[next] != noGap {
				break
			}
		}
		if !slices.ContainsFunc(all, func(i int) bool { return !fillers[w.list[i]] }) {
			return nil
		}
		return all
	}
	var beside []int
	if w.gaps[start] == noGap {
		beside = run(start-1, -1)
	}
	if end < len(w.list) && w.gaps[end] == noGap {
		beside = append(beside, run(end, 1)...)
	}
	if beside == nil { // alone in its brackets: "paste (fără gluten)"
		if beside = run(start-1, -1); beside == nil && start == 0 {
			beside = run(end, 1)
		}
	}
	for _, i := range beside {
		w.free[i] |= free
	}
}

// frees tells whether the name says it is free of the allergen, or is a food that only sounds like it.
func frees(name string, a Allergen) bool {
	w := readName(name)
	for i := range w.free {
		if (w.own[i]|w.free[i])&bits[a] != 0 {
			return true
		}
	}
	return slices.ContainsFunc(notPhrases[a], func(k keyword) bool {
		return slices.ContainsFunc(k.starts(w.list), func(i int) bool { return !w.from(i).brokenIn(len(k.parts)) })
	})
}

// brokenIn tells whether a gap stands between the first n words.
func (w words) brokenIn(n int) bool {
	return w.gaps != nil && slices.ContainsFunc(w.gaps[1:n], func(g gap) bool { return g != noGap })
}
