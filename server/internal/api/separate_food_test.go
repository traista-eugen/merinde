package api

import (
	"fmt"
	"math/rand/v2"
	"slices"
	"strings"
	"sync"
	"testing"
	"time"
)

const acasa = "aaaaaaaa-aaaa-aaaa-aaaa-aaaaaaaaaaaa"

// dinner is what the plan shows for the one meal of these tests, the shared dish first.
func (h *homes) dinner(token string) []any {
	h.t.Helper()
	return h.want("GET", "/v1/plan?from=2026-11-01&dishes=all", token, "", 200)["meals"].([]any)
}

func listOf(value any) []string {
	list := []string{}
	if value != nil {
		for _, one := range value.([]any) {
			list = append(list, one.(string))
		}
	}
	return list
}

func idsIn(dishes []any) []string {
	ids := []string{}
	for _, dish := range dishes {
		ids = append(ids, at(dish, "id").(string))
	}
	return ids
}

// Ana and Dan eat the soup, and Ioana something else.
func TestSeparateFood(t *testing.T) {
	t.Parallel()
	h := newHomes(t)
	h.exec(`insert into public.member (household_id, user_id) values ('` + acasa + `', '` + h.danID + `')`)
	plan := func(replaces any, rest string) []any {
		t.Helper()
		return h.want("POST", "/v1/plan", h.ana, `{"meals": [{"planned_on": "2026-11-01", "meal": "dinner", "replaces": `+mustJSON(replaces)+`, `+rest+`}]}`, 200)["meals"].([]any)
	}
	soup := `"variant_id": "` + original + `", "servings": 2, "left_out": []`
	forIoana := `"own_dishes": [{"variant_id": "` + noEggs + `", "servings": 1, "for_people": ["` + h.ioanaID + `"], "cook_id": "` + h.ioanaID + `"}]`

	made := plan(nil, soup+`, "ready_at": "19:00", `+forIoana)
	h.is("a row for each dish", float64(len(made)), "2")
	for i, variant := range []string{original, noEggs} {
		h.is("the answer", made[i], fmt.Sprintf(`{"planned_on": "2026-11-01", "meal": "dinner", "dish": %d, "planned": true, "kept": null, "id": "%s", "variant_id": "%s"}`,
			i, at(made[i], "id"), variant))
	}
	dishes := h.dinner(h.ioana)
	soupID, ownID := at(dishes[0], "id").(string), at(dishes[1], "id").(string)
	h.is("the shared dish", dishes[0], `{"id": "`+soupID+`", "planned_on": "2026-11-01", "meal": "dinner", "dish": 0, "variant_id": "`+original+`", "servings": 2,
		"left_out": [], "for_people": null, "eaters": ["`+h.anaID+`", "`+h.danID+`"], "cooked_at": null, "ready_at": "19:00", "no_ready_time": false, "cook_id": "`+h.anaID+`", "cooked_amount": null, "cooked_unit": null, "cooked_servings": null,
		"parts": [{"user_id": "`+h.anaID+`", "part": 1}, {"user_id": "`+h.danID+`", "part": 1}], "to_cook": 2}`)
	h.is("her own", dishes[1], `{"id": "`+ownID+`", "planned_on": "2026-11-01", "meal": "dinner", "dish": 1, "variant_id": "`+noEggs+`", "servings": 1,
		"left_out": [], "for_people": ["`+h.ioanaID+`"], "eaters": ["`+h.ioanaID+`"], "cooked_at": null, "ready_at": "19:00", "no_ready_time": false, "cook_id": "`+h.ioanaID+`", "cooked_amount": null, "cooked_unit": null, "cooked_servings": null,
		"parts": [{"user_id": "`+h.ioanaID+`", "part": 1}], "to_cook": 1}`)
	// An app from before separate food would show the soup as Ioana's too, and hide what is in her dish.
	h.refused("GET", "/v1/plan?from=2026-11-01", h.ana, "", 409, "update_app")
	// It may still have the plan open from before her dish was there. Whatever it does would leave her dish in place unseen.
	for _, id := range []string{soupID, ownID} {
		for _, body := range []string{`{"cooked": true}`, `{"ready_at": "20:00"}`, `{"cook_id": null}`} {
			h.refused("PATCH", "/v1/plan/"+id, h.ana, body, 409, "update_app")
		}
		h.refused("POST", "/v1/plan/remove", h.ana, `{"ids": ["`+nowhere+`", "`+id+`"]}`, 409, "update_app")
	}
	h.refused("PATCH", "/v1/plan/"+soupID, h.bogdan, `{"cooked": true}`, 404, "gone")
	h.is("nothing changed", h.dinner(h.ana), mustJSON(dishes))
	// Nor half of it, next to an ordinary meal.
	h.want("POST", "/v1/plan", h.ana, `{"meals": [{"planned_on": "2026-11-01", "meal": "lunch", "replaces": null, `+soup+`}]}`, 200)
	both := h.dinner(h.ana)
	h.is("lunch too", float64(len(both)), "3")
	h.refused("POST", "/v1/plan/remove", h.ana, `{"ids": `+mustJSON(idsIn(both))+`}`, 409, "update_app")
	h.is("both meals stay", h.dinner(h.ana), mustJSON(both))
	for _, dish := range both {
		if at(dish, "meal") == "lunch" {
			h.want("POST", "/v1/plan/remove", h.ana, `{"ids": ["`+at(dish, "id").(string)+`"]}`, 204)
		}
	}
	h.is("an ordinary meal alone can go", h.dinner(h.ana), mustJSON(dishes))
	h.is("days without separate food", h.want("GET", "/v1/plan?from=2026-11-02", h.ana, "", 200), `{"meals": []}`)
	h.is("sent again after a lost answer", plan(nil, soup+`, "ready_at": "19:00", `+forIoana), mustJSON(made))

	// One time for the meal; the rest is per dish.
	path := "/v1/plan/" + ownID + "?dishes=all"
	h.is("the time", at(h.want("PATCH", path, h.dan, `{"ready_at": "18:15"}`, 200), "ready_at"), `"18:15"`)
	h.want("PATCH", path, h.dan, `{"cook_id": null}`, 200)
	h.is("cooked", at(h.want("PATCH", path, h.dan, `{"cooked": true, "ready_at": "18:15", "cook_id": null}`, 200), "for_people"), `["`+h.ioanaID+`"]`)
	now := h.dinner(h.ana)
	h.is("the whole meal's", at(now[0], "ready_at"), `"18:15"`)
	h.is("not the other dish's cook", at(now[0], "cook_id"), `"`+h.anaID+`"`)
	h.is("nor is that cooked", at(now[0], "cooked_at"), "null")
	h.is("her dish has none", at(now[1], "cook_id"), "null")
	h.want("PATCH", "/v1/plan/"+soupID+"?dishes=all", h.dan, `{"no_ready_time": true}`, 200)
	now = h.dinner(h.ana)
	h.is("no time for either", at(now[1], "no_ready_time"), "true")
	h.is("which makes nobody the cook of the other", at(now[1], "cook_id"), "null")

	// Who saw something else changes nothing.
	for name, replaces := range map[string]any{"one of them": soupID, "in a list": []string{soupID}, "another": []string{soupID, nowhere}, "none": nil, "an empty list": []string{}} {
		h.is(name, at(plan(replaces, `"variant_id": "`+noEggs+`"`), 0, "kept"), `"changed"`)
	}
	h.is("cooked", at(plan([]string{ownID, soupID}, `"variant_id": "`+noEggs+`"`), 0, "kept"), `"cooked"`)
	h.is("nothing changed", h.dinner(h.ana), mustJSON(now))

	// The cooked dish stays as it is, with the rest new.
	again := plan([]string{ownID, soupID}, `"variant_id": "`+noEggs+`", "left_out": ["`+h.danID+`"], "own_dishes": [{"id": "`+ownID+`"}]`)
	h.is("her dish", at(again[1], "id"), `"`+ownID+`"`)
	now = h.dinner(h.ana)
	h.is("only Ana is left on the shared one", at(now[0], "eaters"), `["`+h.anaID+`"]`)
	h.is("Dan is out", at(now[0], "left_out"), `["`+h.danID+`"]`)
	h.is("Ioana isn't", at(now[1], "for_people"), `["`+h.ioanaID+`"]`)

	// Only the shared dish goes, and then all.
	h.want("POST", "/v1/plan/remove?dishes=all", h.ana, `{"ids": ["`+at(now[0], "id").(string)+`"]}`, 204)
	now = h.dinner(h.ana)
	h.is("hers is the shared one", at(now, 0, "dish"), "0")
	h.is("for her", at(now, 0, "eaters"), `["`+h.ioanaID+`"]`)
	h.want("POST", "/v1/plan/remove?dishes=all", h.ana, `{"ids": `+mustJSON(idsIn(now))+`}`, 204)
	h.is("nothing left", h.dinner(h.ana), "[]")

	own := func(dishes string) string { return soup + `, "own_dishes": ` + dishes }
	for _, rest := range []string{own(`{}`), own(`[{}]`), own(`[{"variant_id": "` + noEggs + `"}]`), own(`[{"variant_id": "` + noEggs + `", "for_people": []}]`),
		own(`[{"variant_id": "` + noEggs + `", "for_people": [null]}]`), own(`[{"id": "` + ownID + `", "variant_id": "` + noEggs + `", "for_people": ["` + h.danID + `"]}]`),
		own(`[{"variant_id": "` + noEggs + `", "for_people": ["` + h.danID + `"]}, {"variant_id": "` + noEggs + `", "for_people": ["` + h.danID + `"]}]`),
		`"variant_id": "` + original + `", "eaters": ["` + h.anaID + `"], "own_dishes": [{"variant_id": "` + noEggs + `", "for_people": ["` + h.danID + `"]}]`,
		`"variant_id": "` + original + `", "left_out": ["` + h.danID + `"], "own_dishes": [{"variant_id": "` + noEggs + `", "for_people": ["` + h.danID + `"]}]`,
		`"id": "` + soupID + `"`, `"id": null`} {
		h.refused("POST", "/v1/plan", h.ana, `{"meals": [{"planned_on": "2026-11-01", "meal": "dinner", "replaces": [], `+rest+`}]}`, 400, "invalid_request")
	}
	h.refused("POST", "/v1/plan", h.ana, `{"meals": [{"planned_on": "2026-11-01", "meal": "dinner", "replaces": [null], `+soup+`}]}`, 400, "invalid_request")
	h.is("nothing was saved", h.dinner(h.ana), "[]")
}

// A cooked dish stays when its people leave. When it wasn't cooked after all, the meal goes on without it.
func TestNotCookedAfterAll(t *testing.T) {
	t.Parallel()
	h := newHomes(t)
	plan := func() (soup, own string) {
		t.Helper()
		h.exec(`delete from public.meal_plan_entry where planned_on = '2026-11-01'`)
		h.want("POST", "/v1/plan", h.ana, `{"meals": [{"planned_on": "2026-11-01", "meal": "dinner", "replaces": null, "variant_id": "`+original+`", "left_out": [],
			"own_dishes": [{"variant_id": "`+noEggs+`", "for_people": ["`+h.ioanaID+`"]}]}]}`, 200)
		ids := idsIn(h.dinner(h.ana))
		return ids[0], ids[1]
	}
	leave := func(person string) { t.Helper(); h.exec(`delete from public.member where user_id = '` + person + `'`) }

	soup, own := plan()
	h.want("PATCH", "/v1/plan/"+own+"?dishes=all", h.ana, `{"cooked": true}`, 200)
	h.is("someone eats both", h.want("PATCH", "/v1/plan/"+own+"?dishes=all", h.ana, `{"cooked": false}`, 200), mustJSON(h.dinner(h.ana)[1]))
	h.want("PATCH", "/v1/plan/"+own+"?dishes=all", h.ana, `{"cooked": true}`, 200)
	leave(h.ioanaID)
	h.is("her dish stays while it is cooked", at(h.dinner(h.ana), 1, "eaters"), "[]")
	h.is("then the answer is the shared one", at(h.want("PATCH", "/v1/plan/"+own+"?dishes=all", h.ana, `{"cooked": false}`, 200), "id"), `"`+soup+`"`)
	h.is("which is all there is", mustJSON(idsIn(h.dinner(h.ana))) == mustJSON([]string{soup}), "true")
	h.refused("PATCH", "/v1/plan/"+own+"?dishes=all", h.ana, `{"cooked": false}`, 404, "gone")

	h.exec(`insert into public.member (household_id, user_id) values ('` + acasa + `', '` + h.ioanaID + `')`)
	soup, own = plan()
	h.want("PATCH", "/v1/plan/"+soup+"?dishes=all", h.ana, `{"cooked": true}`, 200)
	leave(h.anaID)
	h.is("the soup stays while it is cooked", at(h.dinner(h.ioana), 0, "eaters"), "[]")
	meal := h.want("PATCH", "/v1/plan/"+soup+"?dishes=all", h.ioana, `{"cooked": false}`, 200)
	h.is("then hers takes its place", at(meal, "id"), `"`+own+`"`)
	h.is("as the shared one", at(meal, "dish"), "0")
	h.is("and is the meal", mustJSON(h.dinner(h.ioana)) == mustJSON([]any{meal}), "true")
}

// Dan is left out of a dinner by name, Ioana joins, and it is cooked for her and Ana. When Ana leaves, Dan doesn't come
// to have eaten it, as Ioana did. Once nobody is left who did, it is for everyone, as before.
func TestLeftOutOfACookedDishStaysSo(t *testing.T) {
	t.Parallel()
	h := newHomes(t)
	h.exec(`delete from public.member where user_id in ('` + h.bogdanID + `', '` + h.ioanaID + `')`)
	join := func(id string) {
		h.exec(`insert into public.member (household_id, user_id) values ('` + acasa + `', '` + id + `')`)
	}
	join(h.danID)
	h.want("POST", "/v1/plan", h.ana, `{"meals": [{"planned_on": "2026-11-01", "meal": "dinner", "replaces": null, "variant_id": "`+original+`",
		"servings": 1, "left_out": ["`+h.danID+`"]}]}`, 200)
	join(h.ioanaID)
	id := at(h.dinner(h.ana)[0], "id").(string)
	h.want("PATCH", "/v1/plan/"+id+"?dishes=all", h.ana, `{"cooked": true}`, 200)
	h.exec(`delete from public.member where user_id = '` + h.anaID + `'`)
	now := h.dinner(h.ioana)[0]
	h.is("left out", at(now, "left_out"), `["`+h.danID+`"]`)
	h.is("who ate it", at(now, "eaters"), `["`+h.ioanaID+`"]`)
	h.exec(`delete from public.member where user_id = '` + h.ioanaID + `'`)
	now = h.dinner(h.dan)[0]
	h.is("left out in the end", at(now, "left_out"), `[]`)
	h.is("who eats in the end", at(now, "eaters"), `null`)
}

// Whatever happens to a meal, everyone is on one dish of it or left out by name, and what is cooked keeps its people.
func TestNobodyIsOnTwoDishesOrOnNone(t *testing.T) {
	t.Parallel()
	const rounds = 300
	h := newHomes(t)
	h.exec(`delete from public.member where user_id = '` + h.bogdanID + `'`)
	variants := []string{}
	for i := range 7 {
		variants = append(variants, fmt.Sprintf("aaaaaaaa-0000-0000-0001-00000000000%d", i))
		h.exec(`insert into public.recipe_variant (id, household_id, recipe_id, name) values ('` + variants[i] + `', '` + acasa + `', '` + anasSoup + `', 'v')`)
	}
	tokens := map[string]string{h.anaID: h.ana, h.ioanaID: h.ioana, h.bogdanID: h.bogdan, h.danID: h.dan}
	all := []string{h.anaID, h.ioanaID, h.bogdanID, h.danID}
	members := []string{h.anaID, h.ioanaID}
	cookedFor := map[string][]string{} // the members when a dish was cooked
	seed := rand.Uint64()
	random := rand.New(rand.NewPCG(seed, 0))
	log := []string{}
	fail := func(format string, args ...any) {
		t.Helper()
		t.Fatalf("seed %d: %s\n%s", seed, fmt.Sprintf(format, args...), strings.Join(log[max(0, len(log)-6):], "\n"))
	}
	token := func() string { return tokens[members[random.IntN(len(members))]] }
	eaters := func(dish any) []string {
		if at(dish, "eaters") == nil {
			return slices.Clone(members)
		}
		return listOf(at(dish, "eaters"))
	}
	// where is the variant someone eats, or "out".
	where := func(dishes []any, person string) []string {
		found := []string{}
		for _, dish := range dishes {
			if slices.Contains(eaters(dish), person) {
				found = append(found, at(dish, "variant_id").(string))
			}
			if slices.Contains(listOf(at(dish, "left_out")), person) {
				found = append(found, "out")
			}
		}
		return found
	}
	done := map[string]int{}

	for range rounds {
		was, wasMembers := h.dinner(token()), slices.Clone(members)
		mayBeOut := []string{} // who this may leave out by name
		asked := map[string]string{}
		what := []string{"plan", "plan", "plan", "remove", "cook", "leave", "join"}[random.IntN(7)]
		switch what {
		case "plan":
			food := random.Perm(len(variants))
			groups := [4][]string{} // the shared dish, the own ones, and left out
			for _, person := range members {
				i := random.IntN(4)
				groups[i] = append(groups[i], person)
			}
			specs := [3]map[string]any{}
			for i := range specs {
				specs[i] = map[string]any{"variant_id": variants[food[i]], "servings": 1}
			}
			// Often as the app does it: what is cooked stays, with its people. Sometimes a dish moves to another place.
			usesIDs := false
			if random.IntN(4) > 0 {
				places := []int{0, 1, 2}
				if random.IntN(3) == 0 {
					places = random.Perm(3)
				}
				for n, dish := range was {
					i := places[n]
					if at(dish, "cooked_at") == nil && random.IntN(2) == 0 {
						continue
					}
					ate := eaters(dish)
					for j := range groups {
						groups[j] = slices.DeleteFunc(groups[j], func(p string) bool { return slices.Contains(ate, p) })
					}
					groups[i] = ate
					specs[i] = map[string]any{"id": at(dish, "id")}
					usesIDs = true
				}
			}
			request := specs[0]
			request["planned_on"], request["meal"], request["replaces"], request["left_out"] = "2026-11-01", "dinner", idsIn(was), append([]string{}, groups[3]...)
			own := []map[string]any{}
			for i := 1; i < 3; i++ {
				if len(groups[i]) > 0 || specs[i]["id"] != nil {
					specs[i]["for_people"] = groups[i]
					own = append(own, specs[i])
				}
			}
			request["own_dishes"] = own
			log = append(log, "plan "+mustJSON(request))
			first := h.want("POST", "/v1/plan", token(), mustJSON(map[string]any{"meals": []any{request}}), 200)["meals"].([]any)[0]
			what += " " + fmt.Sprint(at(first, "kept"))
			if at(first, "planned") == false {
				if got := mustJSON(h.dinner(token())); got != mustJSON(was) {
					fail("it wasn't planned, and changed: %s\nfrom %s", got, mustJSON(was))
				}
				break
			}
			mayBeOut = groups[3]
			variantOf := func(i int) string {
				for _, dish := range was {
					if at(dish, "id") == specs[i]["id"] {
						return at(dish, "variant_id").(string)
					}
				}
				return specs[i]["variant_id"].(string)
			}
			if !usesIDs { // an answer that got lost
				planned := h.dinner(token())
				again := h.want("POST", "/v1/plan", token(), mustJSON(map[string]any{"meals": []any{request}}), 200)
				if at(again, "meals", 0, "planned") != true || mustJSON(h.dinner(token())) != mustJSON(planned) {
					fail("sent again: %s\nand before %s", mustJSON(again), mustJSON(planned))
				}
			}
			sharedStays := specs[0]["id"] != nil && specs[0]["id"] == at(was, 0, "id") && at(was, 0, "cooked_at") != nil
			for i, group := range groups {
				for _, person := range group {
					switch {
					case i == 3 && !sharedStays:
						asked[person] = "out"
					case i == 0 && !sharedStays, i == 1, i == 2:
						asked[person] = variantOf(i)
					}
				}
			}
			if sharedStays { // whoever loses an own dish isn't moved to it
				mayBeOut = []string{}
				for _, dish := range was[1:] {
					mayBeOut = append(mayBeOut, eaters(dish)...)
				}
			}
			if len(groups[1]) == 0 && len(groups[2]) == 0 && len(groups[3]) == len(members) {
				clear(asked) // leaving out everyone leaves out nobody
			}
		case "remove":
			ids := slices.DeleteFunc(idsIn(was), func(string) bool { return random.IntN(2) == 0 })
			log = append(log, "remove "+mustJSON(ids))
			h.want("POST", "/v1/plan/remove?dishes=all", token(), `{"ids": `+mustJSON(ids)+`}`, 204)
			if len(was) > 0 && (slices.Contains(ids, at(was[0], "id").(string)) || at(was[0], "cooked_at") != nil) {
				mayBeOut = members
			}
		case "cook":
			if len(was) == 0 {
				continue
			}
			dish := was[random.IntN(len(was))]
			id := at(dish, "id").(string)
			log = append(log, fmt.Sprintf("cook %s: %t", id, at(dish, "cooked_at") == nil))
			h.want("PATCH", "/v1/plan/"+id+"?dishes=all", token(), fmt.Sprintf(`{"cooked": %t}`, at(dish, "cooked_at") == nil), 200)
			cookedFor[id] = slices.Clone(members)
		case "leave":
			if len(members) == 1 {
				continue
			}
			i := random.IntN(len(members))
			log = append(log, "leave "+members[i])
			h.exec(`delete from public.member where user_id = '` + members[i] + `'`)
			for id := range cookedFor { // coming back is joining later
				cookedFor[id] = slices.DeleteFunc(cookedFor[id], func(p string) bool { return p == members[i] })
			}
			members = slices.Delete(members, i, i+1)
		case "join":
			if len(members) == len(all) {
				continue
			}
			person := all[slices.IndexFunc(all, func(p string) bool { return !slices.Contains(members, p) })]
			log = append(log, "join "+person)
			h.exec(`insert into public.member (household_id, user_id) values ('` + acasa + `', '` + person + `')`)
			members = append(members, person)
		}
		done[what]++

		now := h.dinner(token())
		log = append(log, "  now "+mustJSON(now))
		if len(now) > 3 || len(now) > 0 && mustJSON(at(now[0], "dish")) != "0" {
			fail("%d dishes, the first is %v", len(now), at(now, 0, "dish"))
		}
		if len(now) == 0 {
			continue
		}
		for _, dish := range now {
			if at(dish, "cooked_at") == nil && len(eaters(dish)) == 0 {
				fail("a dish for nobody")
			}
		}
		for _, person := range members {
			found := where(now, person)
			joinedLater := at(now[0], "cooked_at") != nil && !slices.Contains(cookedFor[at(now[0], "id").(string)], person)
			if len(found) != 1 && !(len(found) == 0 && joinedLater) {
				fail("%s has %v", person, found)
			}
			if want, ok := asked[person]; ok && (len(found) == 0 || found[0] != want) {
				fail("%s has %v, and should have %s", person, found, want)
			}
			if len(found) == 1 && found[0] == "out" && !slices.Contains(mayBeOut, person) && !slices.Contains(where(was, person), "out") {
				fail("%s was never left out", person)
			}
		}
		for _, dish := range was {
			i := slices.IndexFunc(now, func(d any) bool { return at(d, "id") == at(dish, "id") })
			if at(dish, "cooked_at") == nil || i < 0 || at(now[i], "cooked_at") == nil {
				if at(dish, "cooked_at") != nil && i < 0 && what != "remove" && !(what == "cook" && len(eaters(dish)) == 0) {
					fail("a cooked dish is gone")
				}
				continue
			}
			ate := slices.DeleteFunc(slices.Clone(listOf(at(dish, "eaters"))), func(p string) bool { return !slices.Contains(members, p) })
			if at(dish, "eaters") == nil {
				ate = slices.DeleteFunc(slices.Clone(wasMembers), func(p string) bool { return !slices.Contains(members, p) })
			}
			got := eaters(now[i])
			slices.Sort(ate)
			slices.Sort(got)
			// With nobody left it was for, a meal without other dishes counts for everyone, as before.
			id := at(dish, "id").(string)
			ateThen := slices.ContainsFunc(ate, func(p string) bool { return slices.Contains(cookedFor[id], p) })
			if len(ate) > 0 && !slices.Equal(ate, got) && (at(now[i], "eaters") != nil || ateThen) {
				fail("a cooked dish was for %v, and now %v", ate, got)
			}
		}
	}
	t.Logf("seed %d: %v", seed, done)
}

// Two people change the same meal at once: one of them wins, whole.
func TestTwoPeopleChangeTheSameMeal(t *testing.T) {
	t.Parallel()
	h := newHomes(t)
	for i := range 15 {
		h.want("POST", "/v1/plan/remove?dishes=all", h.ana, `{"ids": `+mustJSON(idsIn(h.dinner(h.ana)))+`}`, 204)
		request := func(replaces any, variant, own string, servings int) string {
			return fmt.Sprintf(`{"meals": [{"planned_on": "2026-11-01", "meal": "dinner", "replaces": %s, "variant_id": "%s", "servings": %d, "left_out": [],
				"own_dishes": [{"variant_id": "%s", "servings": 1, "for_people": ["%s"]}]}]}`, mustJSON(replaces), variant, servings, own, h.ioanaID)
		}
		seen := []string{}
		if i%2 == 0 {
			h.want("POST", "/v1/plan", h.ana, `{"meals": [{"planned_on": "2026-11-01", "meal": "dinner", "replaces": null, "variant_id": "`+original+`"}]}`, 200)
			seen = idsIn(h.dinner(h.ana))
		}
		var wait sync.WaitGroup
		var planned [2]any
		for n, token := range []string{h.ana, h.ioana} {
			wait.Go(func() {
				variants := []string{original, noEggs}
				answer := h.want("POST", "/v1/plan", token, request(seen, variants[n], variants[1-n], 3), 200)
				planned[n] = at(answer, "meals", 0, "planned")
			})
		}
		wait.Wait()
		if planned[0] == planned[1] {
			t.Errorf("planned: %v", planned)
		}
		if dishes := h.dinner(h.ana); len(dishes) != 2 || at(dishes[0], "variant_id") == at(dishes[1], "variant_id") {
			t.Errorf("a mix of both: %s", mustJSON(dishes))
		}
	}
}

// Someone leaves while a dish is planned for them. Neither waits for the other for ever, and no dish is left for nobody.
func TestLeavingWhileADishIsPlanned(t *testing.T) {
	t.Parallel()
	h := newHomes(t)
	for range 15 {
		h.exec(`delete from public.meal_plan_entry`)
		var wait sync.WaitGroup
		wait.Go(func() {
			h.want("POST", "/v1/plan", h.ana, `{"meals": [{"planned_on": "2026-11-01", "meal": "dinner", "replaces": null, "variant_id": "`+original+`", "cook_id": "`+h.ioanaID+`",
				"own_dishes": [{"variant_id": "`+noEggs+`", "for_people": ["`+h.ioanaID+`"]}]}]}`, 200)
		})
		wait.Go(func() {
			if _, err := h.d.Owner.Exec(t.Context(), `delete from public.member where user_id = '`+h.ioanaID+`'`); err != nil {
				t.Error(err)
			}
		})
		wait.Wait()
		dishes := h.dinner(h.ana)
		h.is("only the shared dish", float64(len(dishes)), "1")
		h.is("which is for everyone", at(dishes, 0, "eaters"), "null")
		h.exec(`insert into public.member (household_id, user_id) values ('` + acasa + `', '` + h.ioanaID + `')`)
	}
}

// The same in the worst order: the plan starts once leaving has locked the member, and before it gets to the plan.
func TestLeavingAndPlanningDontWaitForEachOther(t *testing.T) {
	t.Parallel()
	h := newHomes(t)
	leaving, err := h.d.Owner.Begin(t.Context())
	if err != nil {
		t.Fatal(err)
	}
	defer leaving.Rollback(t.Context())
	if _, err := leaving.Exec(t.Context(), `select from public.member where user_id = '`+h.ioanaID+`' for update`); err != nil {
		t.Fatal(err)
	}
	var wait sync.WaitGroup
	wait.Go(func() {
		h.want("POST", "/v1/plan", h.ana, `{"meals": [{"planned_on": "2026-11-01", "meal": "dinner", "replaces": null, "variant_id": "`+original+`", "cook_id": "`+h.ioanaID+`",
			"own_dishes": [{"variant_id": "`+noEggs+`", "for_people": ["`+h.ioanaID+`"]}]}]}`, 200)
	})
	for i := 0; h.sql(`select count(*) from pg_locks l join pg_stat_activity a on a.pid = l.pid where a.datname = current_database() and not l.granted`) == "0"; i++ {
		if i == 1000 {
			t.Fatal("the plan never waited")
		}
		time.Sleep(5 * time.Millisecond)
	}
	if _, err := leaving.Exec(t.Context(), `delete from public.member where user_id = '`+h.ioanaID+`'`); err != nil {
		t.Error(err)
	}
	if err := leaving.Commit(t.Context()); err != nil {
		t.Error(err)
	}
	wait.Wait()
	dishes := h.dinner(h.ana)
	h.is("only the shared dish", float64(len(dishes)), "1")
}

// A plan by an app that shows one dish per meal leaves a meal with several alone, and doesn't pay for it.
func TestPlanWithAILeavesSeparateFood(t *testing.T) {
	t.Parallel()
	c := newPlanners(t)
	c.exec(`insert into public.meal_plan_entry (household_id, planned_on, meal, dish, recipe_variant_id, servings, for_people) values
		('` + acasa + `', '2026-10-30', 'lunch', 1, '` + cake + `', 1, '{` + c.anaID + `}')`)
	got := c.ask("plan", `"meals": [{"planned_on": "2026-10-30", "meal": "lunch", "replaces": "`+anasLunch+`"}]`, 200)
	c.is("kept", at(got, "meals", 0, "kept"), `"changed"`)
	if n := len(c.fake.Requests()); n != 0 {
		t.Errorf("%d requests to the AI", n)
	}
	if n := c.sql(`select count(*)::text from public.meal_plan_entry where planned_on = '2026-10-30' and meal = 'lunch' and household_id = '` + acasa + `'`); n != "2" {
		t.Errorf("%s dishes", n)
	}
}
