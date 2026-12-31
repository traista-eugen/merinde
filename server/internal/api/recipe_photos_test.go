package api

import (
	"context"
	"fmt"
	"slices"
	"strconv"
	"strings"
	"sync"
	"sync/atomic"
	"testing"
)

// Photos on recipes (#117) and their steps (#118). Which step is which, and where photos go when a recipe changes, is
// tested in the database (recipe_photos.test.sql); here, that everything that saves a version goes through it.

func shot(n int) string { return fmt.Sprintf("cccccccc-0000-0000-0000-%012d", n) }

// send stores photos 1 to count of Ana's household. Only the rows: nobody looks at them here.
func (h *homes) send(count int) {
	h.exec(`insert into public.photo (id, household_id, kind, bytes, width, height)
		select ('cccccccc-0000-0000-0000-' || lpad(n::text, 12, '0'))::uuid, '` + acasa + `', 'recipe', 9, 60, 40
		from generate_series(1, ` + strconv.Itoa(count) + `) n`)
}

// withSteps gives both variants of Ana's soup the same three steps, in every version.
func (h *homes) withSteps() {
	h.exec(`update public.recipe_version set content = '{"servings": 4, "ingredients": [{"name": "Morcovi", "allergens": []}],
			"steps": ["Taie.", "Fierbe.", "Servește."]}', from_steps = case when version > 1 then '{1,2,3}'::smallint[] end
		where recipe_variant_id in ('` + original + `', '` + noEggs + `')`)
}

func place(photo int, version string, step any) string {
	return `{"photo_id": "` + shot(photo) + `", "version_id": "` + version + `", "step": ` + mustJSON(step) + `}`
}

func ofPhoto(photo int) string { return `{"photo_id": "` + shot(photo) + `"}` }

func photosOf(variant, action string) string { return "/v1/variants/" + variant + "/photos" + action }

// places says where the photos of an answer are: "1: 3 4, 2: 1, other: 2".
func places(answer any) string {
	var steps, on []string
	list, ok := at(answer, "photos").([]any)
	if !ok {
		return "no photos in the answer"
	}
	for _, p := range list {
		step := "other"
		if n, ok := at(p, "step").(float64); ok {
			step = strconv.Itoa(int(n))
		}
		if len(steps) == 0 || steps[len(steps)-1] != step {
			steps, on = append(steps, step), append(on, step+":")
		}
		id := at(p, "id").(string)
		on[len(on)-1] += " " + strings.TrimLeft(id[len(id)-12:], "0")
	}
	return strings.Join(on, ", ")
}

// now is the newest version of a variant, as everyone's list shows it.
func (h *homes) now(variant string) any {
	h.t.Helper()
	for _, r := range at(h.want("GET", "/v1/recipes", h.ioana, "", 200), "recipes").([]any) {
		for _, v := range at(r, "variants").([]any) {
			if at(v, "id") == variant {
				return at(v, "current")
			}
		}
	}
	h.t.Fatalf("no variant %s", variant)
	return nil
}

func TestCovers(t *testing.T) {
	t.Parallel()
	h := newHomes(t)
	h.exec(`insert into public.photo (id, household_id, kind, bytes, width, height) values
		('` + shot(1) + `', 'bbbbbbbb-bbbb-bbbb-bbbb-bbbbbbbbbbbb', 'recipe', 9, 60, 40)`)
	covers := func() string {
		r := at(h.want("GET", "/v1/recipes", h.ioana, "", 200), "recipes", 0)
		return mustJSON([]any{at(r, "cover_photo_id"), at(r, "variants", 0, "cover_photo_id"), at(r, "variants", 1, "cover_photo_id")})
	}
	set := func(photo, replaces string) string {
		return `{"cover_photo_id": ` + photo + `, "replaces": ` + replaces + `}`
	}
	one, two := `"`+anasPhoto+`"`, `"`+anasOther+`"`
	h.isText("none yet", covers(), "[null,null,null]")
	h.is("the recipe's", h.want("PATCH", "/v1/recipes/"+anasSoup, h.ana, set(one, "null"), 200), `{"id": "`+anasSoup+`", "cover_photo_id": `+one+`}`)
	h.is("a variant's own", h.want("PATCH", "/v1/variants/"+noEggs, h.ana, set(two, "null"), 200),
		`{"id": "`+noEggs+`", "name": "No eggs", "is_favourite": false, "cover_photo_id": `+two+`}`)
	h.isText("everyone sees them", covers(), "["+one+",null,"+two+"]")
	h.want("PATCH", "/v1/variants/"+noEggs, h.ana, `{"is_favourite": true}`, 200)
	h.isText("another change leaves them", covers(), "["+one+",null,"+two+"]")

	for path, now := range map[string]string{"/v1/recipes/" + anasSoup: one, "/v1/variants/" + noEggs: two} {
		other := map[string]string{one: two, two: one}[now]
		h.want("PATCH", path, h.ioana, set(now, "null"), 200) // the answer to the first was lost
		// A photo that waited for internet, and meanwhile someone chose another.
		h.refused("PATCH", path, h.ioana, set(other, "null"), 409, "changed")
		h.refused("PATCH", path, h.ioana, set("null", other), 409, "changed")
		// Not there, or another household's: the same answer.
		h.refused("PATCH", path, h.ioana, set(`"`+nowhere+`"`, now), 404, "gone")
		h.refused("PATCH", path, h.ioana, set(`"`+shot(1)+`"`, now), 404, "gone")
		for _, body := range []string{`{}`, `{"replaces": null}`, `{"cover_photo_id": ` + one + `}`, set(`"x"`, "null"), set(one, "3")} {
			h.refused("PATCH", path, h.ioana, body, 400, "invalid_request")
		}
		h.isText("nothing changed", covers(), "["+one+",null,"+two+"]")
	}
	h.refused("PATCH", "/v1/recipes/"+nowhere, h.ana, set(one, "null"), 404, "gone")
	h.refused("PATCH", "/v1/variants/"+nowhere, h.ana, set(one, "null"), 404, "gone")
	// Refused for its cover, the rest isn't saved either.
	h.refused("PATCH", "/v1/variants/"+noEggs, h.ana, `{"name": "x", "cover_photo_id": null, "replaces": null}`, 409, "changed")
	h.isText("the name", h.sql(`select name from public.recipe_variant where id = $1`, noEggs), "No eggs")

	h.want("PATCH", "/v1/recipes/"+anasSoup, h.ioana, set(two, one), 200)
	h.isText("another one", covers(), "["+two+",null,"+two+"]")
	h.want("PATCH", "/v1/variants/"+noEggs, h.ioana, set("null", two), 200)
	h.isText("the variant shows the recipe's again", covers(), "["+two+",null,null]")
	h.want("DELETE", "/v1/photos/"+anasOther, h.ana, "", 204)
	h.isText("deleted", covers(), "[null,null,null]")
}

func TestStepPhotos(t *testing.T) {
	t.Parallel()
	h := newHomes(t)
	h.withSteps()
	h.send(9)
	added := h.want("POST", photosOf(original, ""), h.ana, `{"photo_id": "`+shot(1)+`", "version_id": "`+version2+`", "step": 2, "caption": " Așa de maro  "}`, 200)
	h.is("the newest version", at(added, "version_id"), `"`+version2+`"`)
	when, _ := at(added, "photos", 0, "created_at").(string)
	h.is("the photo", at(added, "photos"), `[{"id": "`+shot(1)+`", "step": 2, "caption": "Așa de maro", "width": 60, "height": 40, "created_by": null, "created_at": "`+when+`"}]`)
	if when == "" {
		t.Error("without its time")
	}
	h.want("POST", photosOf(original, ""), h.ioana, place(2, version2, nil), 200)
	added = h.want("POST", photosOf(original, ""), h.ioana, place(3, version2, 1), 200)
	h.isText("in order", places(added), "1: 3, 2: 1, other: 2")
	h.is("again, after a lost answer", h.want("POST", photosOf(original, ""), h.ioana, place(3, version2, 3), 200), mustJSON(added))
	h.is("everyone sees them", at(h.now(original), "photos"), mustJSON(at(added, "photos")))
	h.is("the other variant has none", at(h.now(noEggs), "photos"), `[]`)

	h.isText("moved", places(h.want("POST", photosOf(original, "/move"), h.ioana, place(2, version2, 1), 200)), "1: 3 2, 2: 1")
	h.isText("to none", places(h.want("POST", photosOf(original, "/move"), h.ioana, place(3, version2, nil), 200)), "1: 2, 2: 1, other: 3")
	h.refused("POST", photosOf(original, "/move"), h.ioana, place(2, version1, 1), 409, "changed") // there is a newer version
	h.refused("POST", photosOf(original, "/move"), h.ioana, place(2, version2, 4), 400, "invalid_request")
	h.refused("POST", photosOf(original, "/move"), h.ioana, place(4, version2, 1), 404, "gone")

	caption := func(value string, status int) map[string]any {
		return h.want("PATCH", "/v1/photos/"+shot(1), h.ioana, `{"caption": `+value+`}`, status)
	}
	h.is("a caption", caption(`" Maro "`, 200), `{"id": "`+shot(1)+`", "caption": "Maro"}`)
	h.is("120 characters", at(caption(`"`+strings.Repeat("ă", 120)+`"`, 200), "caption"), `"`+strings.Repeat("ă", 120)+`"`)
	caption(`"`+strings.Repeat("ă", 121)+`"`, 400)
	h.is("none", caption(`"  "`, 200), `{"id": "`+shot(1)+`", "caption": null}`)
	h.is("one line", at(caption(`" Așa\r\nde\tmaro\u2028\u0007 nu mai mult\n"`, 200), "caption"), `"Așa de maro nu mai mult"`)
	h.refused("PATCH", "/v1/photos/"+shot(1), h.ioana, `{"caption": "a\u0000b"}`, 400, "invalid_request")
	h.refused("PATCH", "/v1/photos/"+shot(1), h.ioana, `{"caption": "\u0000"}`, 400, "invalid_request")
	h.is("no zero", at(h.now(original), "photos", 1, "caption"), `"Așa de maro nu mai mult"`)
	h.refused("PATCH", "/v1/photos/"+shot(1), h.ioana, `{}`, 400, "invalid_request")
	h.refused("PATCH", "/v1/photos/"+anasPhoto, h.ioana, `{"caption": "x"}`, 404, "gone") // on no step

	// Off one variant, while the other has it.
	h.refused("POST", photosOf(original, "/remove"), h.ioana, ofPhoto(1), 409, "changed")
	h.isText("on the other too", places(h.want("POST", photosOf(noEggs, ""), h.ioana, place(1, version1b, 1), 200)), "1: 1")
	h.isText("off", places(h.want("POST", photosOf(original, "/remove"), h.ioana, ofPhoto(1), 200)), "1: 2, other: 3")
	h.isText("twice", places(h.want("POST", photosOf(original, "/remove"), h.ioana, ofPhoto(1), 200)), "1: 2, other: 3")
	h.isText("still on the other", places(h.now(noEggs)), "1: 1")

	// Its cover goes with it, and the answer says so. The recipe's keeps the photo.
	set := `{"cover_photo_id": "` + shot(1) + `", "replaces": null}`
	h.want("PATCH", "/v1/variants/"+noEggs, h.ioana, set, 200)
	h.refused("POST", photosOf(noEggs, "/remove"), h.ioana, ofPhoto(1), 409, "changed")
	h.want("PATCH", "/v1/recipes/"+anasSoup, h.ioana, set, 200)
	h.is("the cover", at(h.want("POST", photosOf(noEggs, ""), h.ioana, place(1, version1b, 1), 200), "cover_photo_id"), `"`+shot(1)+`"`)
	h.is("off its only variant", h.want("POST", photosOf(noEggs, "/remove"), h.ioana, ofPhoto(1), 200), `{"version_id": "`+version1b+`", "cover_photo_id": null, "photos": []}`)
	h.want("POST", photosOf(noEggs, ""), h.ioana, place(1, version1b, 1), 200)

	h.want("POST", photosOf(noEggs, ""), h.ioana, place(2, version1b, 2), 200)
	h.want("DELETE", "/v1/photos/"+shot(2), h.ana, "", 204)
	h.isText("deleted everywhere", places(h.now(original))+" | "+places(h.now(noEggs)), "other: 3 | 1: 1")

	// Its photo is gone: the phone sends it again, and asks again.
	h.want("DELETE", "/v1/photos/"+anasOther, h.ana, "", 204)
	late := `{"photo_id": "` + anasOther + `", "version_id": "` + version2 + `", "step": 1}`
	h.refused("POST", photosOf(original, ""), h.ana, late, 404, "gone")
	h.want("POST", add(anasOther), h.ana, testJPEG, 200)
	h.is("sent again", at(h.want("POST", photosOf(original, ""), h.ana, late, 200), "photos", 0, "created_by"), `"`+h.anaID+`"`)

	h.refused("POST", photosOf(nowhere, ""), h.ana, place(4, version2, 1), 404, "gone")
	h.refused("POST", photosOf(original, ""), h.ana, place(4, version1b, 1), 404, "gone") // of the other variant
	for path, bodies := range map[string][]string{
		"":        {`{}`, ofPhoto(4), `{"version_id": "` + version2 + `"}`, strings.Replace(place(4, version2, 1), "1}", `"one"}`, 1), strings.Replace(place(4, version2, 1), "}", `, "caption": "`+strings.Repeat("x", 121)+`"}`, 1)},
		"/move":   {`{}`, ofPhoto(3), `{"photo_id": "` + shot(3) + `", "version_id": "` + version2 + `"}`},
		"/remove": {`{}`, `{"photo_id": null}`},
	} {
		for _, body := range bodies {
			h.refused("POST", photosOf(original, path), h.ana, body, 400, "invalid_request")
		}
	}
}

// Every photo goes along when the AI changes the recipe, also one that is added while it thinks, and one that is deleted
// then doesn't cost the answer.
func TestPhotosFollowAnEdit(t *testing.T) {
	t.Parallel()
	started, may := make(chan struct{}, 1), make(chan struct{})
	steps := timed("Spală.", "Taie mărunt.", "Servește.")
	steps[1]["from_step"], steps[2]["from_step"] = "s1", "s1" // the text is the third one's
	change := dish(map[string]any{"change_note": "Altfel", "steps": steps}, spinach)
	c := newCooks(t, slowly(started, may, answers(change)))
	c.withSteps()
	c.send(5)
	for photo, step := range map[int]any{1: 1, 2: 2, 3: 3} {
		c.want("POST", photosOf(original, ""), c.ana, place(photo, version2, step), 200)
	}
	done := make(chan map[string]any)
	go func() {
		done <- c.ask("edits", `"variant_id": "`+original+`", "version": 2, "change": "x"`, 200)
	}()
	<-started
	c.want("POST", photosOf(original, ""), c.ioana, place(4, version2, 1), 200)
	c.want("POST", photosOf(original, ""), c.ioana, place(5, version2, 1), 200)
	c.want("DELETE", "/v1/photos/"+shot(5), c.ioana, "", 204)
	close(may)
	got := <-done
	c.has("the prompt", c.asked(), "s1", "s3")
	c.isText("a reworded step, one that is the same, and one that is gone", places(at(got, "version")), "2: 1 4, 3: 3, other: 2")
	c.is("the list", at(c.now(original), "photos"), mustJSON(at(got, "version", "photos")))

	// "Restore this version" brings the places back, and keeps a photo added since.
	fourth := at(got, "version", "id").(string)
	c.exec(`insert into public.photo (id, household_id, kind, bytes, width, height) values ('` + shot(6) + `', '` + acasa + `', 'recipe', 9, 60, 40)`)
	c.want("POST", photosOf(original, ""), c.ana, place(6, fourth, 1), 200)
	back := c.want("POST", "/v1/variants/"+original+"/versions", c.ana, `{"restore": "`+version2+`", "current": "`+fourth+`"}`, 200)
	c.isText("restored", places(back), "1: 1 4, 2: 2, 3: 3, other: 6")
	history := c.want("GET", "/v1/variants/"+original+"/versions", c.ana, "", 200)
	var all []string
	for _, v := range at(history, "versions").([]any) {
		all = append(all, places(v))
	}
	c.is("the history", mustJSON(all), mustJSON(mustJSON([]string{"1: 1 4, 2: 2, 3: 3, other: 6", "1: 6, 2: 1 4, 3: 3, other: 2", "1: 1 4, 2: 2, 3: 3", ""})))
}

// A photo that waited for internet was taken for a version that isn't the newest any more.
func TestALatePhoto(t *testing.T) {
	t.Parallel()
	steps := timed("Spală.", "Taie mărunt.")
	steps[1]["from_step"] = "s1"
	c := newCooks(t, answers(dish(map[string]any{"change_note": "Altfel", "steps": steps}, spinach)))
	c.withSteps()
	c.send(2)
	c.ask("edits", `"variant_id": "`+original+`", "version": 2, "change": "x"`, 200)
	c.want("POST", photosOf(original, ""), c.ana, place(1, version1, 1), 200)
	got := c.want("POST", photosOf(original, ""), c.ana, place(2, version2, 3), 200)
	c.isText("on its step, or among the others", places(got), "2: 1, other: 2")
	c.is("in the newest version", at(got, "version_id"), mustJSON(at(c.now(original), "id")))
}

func TestPhotosOfNewVariants(t *testing.T) {
	t.Parallel()
	const onTwo = "1: 1, 3: 3"
	changed := map[string]any{"variant_name": "Fără nuci", "change_note": "Altfel", "removed": []string{"i1"}, "steps": timed("Taie.", "Prăjește.", "Servește.")}
	c := newBakers(t, answers(dish(changed, spinach)),
		planOf("2026-11-01", grouped("dinner", "g1", reuse("r3")), grouped("dinner", "g2", toChange("Fără nuci"))), answers(dish(changed, spinach)))
	c.withSteps()
	c.send(4)
	third := c.sql(`select id from public.recipe_version where version = 3 and recipe_variant_id = '` + original + `'`)
	for photo := range 3 {
		c.want("POST", photosOf(original, ""), c.ana, place(photo+1, third, photo+1), 200)
	}
	c.want("POST", photosOf(original, ""), c.ana, place(4, third, nil), 200)
	got := c.ask("variants", `"variant_id": "`+original+`", "version": 3, "request": "x"`, 200)
	c.isText("only of steps that are the same", places(at(got, "variant", "current")), onTwo)
	c.is("no cover of its own", at(got, "variant", "cover_photo_id"), `null`)

	// The same for a dish that a plan makes from a shared one.
	c.exec(`update public.recipe_version set content = content || '{"steps": ["Taie.", "Fierbe.", "Servește."]}' where recipe_variant_id = '` + cake + `'`)
	c.exec(`delete from public.photo where id::text like 'cccccccc%'`)
	c.send(3)
	first := at(c.now(cake), "id").(string)
	for photo := range 3 {
		c.want("POST", photosOf(cake, ""), c.ana, place(photo+1, first, photo+1), 200)
	}
	planned := c.ask("plan", c.ioanaApart(), 200)
	c.is("the shared one", at(planned, "meals", 0, "dishes", 0, "variant_id"), `"`+cake+`"`)
	c.isText("the separate dish", places(c.now(at(planned, "meals", 0, "dishes", 1, "variant_id").(string))), onTwo)
}

func TestManyChangePhotosAtOnce(t *testing.T) {
	t.Parallel()
	h := newHomes(t)
	h.withSteps()
	h.send(20)
	var all []func()
	for n := range 8 {
		all = append(all, func() {
			h.want("POST", photosOf(original, ""), []string{h.ana, h.ioana}[n%2], place(n%7+1, version2, 1), 200) // the first one twice
		})
	}
	together(all...)
	if n := h.sql(`select count(*) filter (where step = 1) || ' ' || count(*) from public.recipe_photo_place where recipe_version_id = $1`, version2); n != "5 7" {
		t.Errorf("on the step, and all: %s", n)
	}

	// Taken off both variants at once, one keeps it.
	for n := 8; n <= 15; n++ {
		h.want("POST", photosOf(original, ""), h.ana, place(n, version2, nil), 200)
		h.want("POST", photosOf(noEggs, ""), h.ana, place(n, version1b, nil), 200)
		var off atomic.Int32
		take := func(who, variant string) func() {
			return func() {
				status, answer, _ := h.do("POST", photosOf(variant, "/remove"), who, ofPhoto(n))
				if status == 200 {
					off.Add(1)
				} else if at(answer, "error", "code") != "changed" {
					t.Errorf("remove: %d %v", status, answer)
				}
			}
		}
		together(take(h.ana, original), take(h.ioana, noEggs))
		if left := h.sql(`select count(distinct recipe_version_id = $2) from public.recipe_photo_place where photo_id = $1`, shot(n), version1b); off.Load() != 1 || left != "1" {
			t.Fatalf("%d took it off, %s variants have it", off.Load(), left)
		}
	}

	// Deleting and everything else at once: each is either before it or after it, and nobody waits for the other.
	current := version2
	for range 10 {
		h.send20Again()
		for n := 1; n <= 4; n++ {
			h.want("POST", photosOf(original, ""), h.ana, place(n, current, n%3+1), 200)
		}
		h.want("PATCH", "/v1/variants/"+noEggs, h.ana, `{"cover_photo_id": "`+shot(1)+`", "replaces": `+mustJSON(at(h.variant(noEggs), "cover_photo_id"))+`}`, 200)
		var next atomic.Value
		either := func(method, path, body string, codes ...string) func() {
			return func() {
				status, answer, _ := h.do(method, path, h.ioana, body)
				code, _ := at(answer, "error", "code").(string)
				if status >= 300 && !slices.Contains(codes, code) {
					t.Errorf("%s %s: %d %v", method, path, status, answer)
				}
			}
		}
		together(
			func() {
				next.Store(at(h.want("POST", "/v1/variants/"+original+"/versions", h.ana, `{"restore": "`+version1+`", "current": "`+current+`"}`, 200), "id"))
			},
			either("DELETE", "/v1/photos/"+shot(1), ""), either("DELETE", "/v1/photos/"+shot(2), ""),
			either("POST", photosOf(original, ""), place(5, current, 1)), either("POST", photosOf(noEggs, ""), place(1, version1b, 1), "gone"),
			either("POST", photosOf(original, "/move"), place(2, current, 3), "gone", "changed"),
			either("PATCH", "/v1/recipes/"+anasSoup, `{"cover_photo_id": "`+shot(2)+`", "replaces": null}`, "gone", "changed"),
			either("POST", photosOf(original, "/remove"), ofPhoto(1), "changed"),
		)
		current, _ = next.Load().(string)
		got := h.sql(`select string_agg(distinct right(photo_id::text, 2), ' ') from public.recipe_photo_place where recipe_version_id = $1`, current)
		if !strings.HasPrefix(got, "03 04 05") {
			t.Errorf("after a deletion the newest version has %s", got)
		}
	}
}

// send20Again brings back what was deleted.
func (h *homes) send20Again() {
	h.exec(`delete from public.photo where id::text like 'cccccccc%'`)
	h.send(20)
}

func (h *homes) variant(id string) any {
	for _, v := range at(h.want("GET", "/v1/recipes", h.ana, "", 200), "recipes", 0, "variants").([]any) {
		if at(v, "id") == id {
			return v
		}
	}
	return nil
}

// meanwhile runs statements in a transaction that stays open until the request waits for it, and then some more.
func (h *homes) meanwhile(first, then, method, path, body string) (status int, answer map[string]any) {
	h.t.Helper()
	tx, err := h.d.Owner.Begin(h.t.Context())
	if err != nil {
		h.t.Fatal(err)
	}
	defer tx.Rollback(context.Background())
	if _, err := tx.Exec(h.t.Context(), first); err != nil {
		h.t.Fatal(err)
	}
	var asking sync.WaitGroup
	asking.Go(func() { status, answer, _ = h.do(method, path, h.ana, body) })
	h.until("it waits", func() bool {
		return h.sql(`select count(*) from pg_locks l join pg_stat_activity a using (pid) where not l.granted and a.datname = current_database()`) != "0"
	})
	if _, err := tx.Exec(h.t.Context(), then); err != nil {
		h.t.Error(err)
	}
	if err := tx.Commit(h.t.Context()); err != nil {
		h.t.Error(err)
	}
	asking.Wait()
	return status, answer
}

func TestAPhotoThatIsDeletedMeanwhile(t *testing.T) {
	t.Parallel()
	h := newHomes(t)
	h.withSteps()
	h.send(3)
	for n := 1; n <= 3; n++ {
		h.want("POST", photosOf(original, ""), h.ana, place(n, version2, n), 200)
	}
	// A version is saved without it. An answer of the AI is paid for, and must not be lost for a photo.
	status, answer := h.meanwhile(`delete from public.photo where id = '`+shot(1)+`'`, `select`,
		"POST", "/v1/variants/"+original+"/versions", `{"restore": "`+version1+`", "current": "`+version2+`"}`)
	h.isText("saved", fmt.Sprint(status, " ", places(answer)), "200 2: 2, 3: 3")

	// To add it, or have it as the cover: as if it had never been there.
	status, answer = h.meanwhile(`delete from public.photo where id = '`+shot(2)+`'`, `select`,
		"POST", photosOf(noEggs, ""), place(2, version1b, 1))
	h.isText("added", fmt.Sprint(status, " ", at(answer, "error", "code")), "404 gone")
	status, answer = h.meanwhile(`delete from public.photo where id = '`+shot(3)+`'`, `select`,
		"PATCH", "/v1/recipes/"+anasSoup, `{"cover_photo_id": "`+shot(3)+`", "replaces": null}`)
	h.isText("the cover", fmt.Sprint(status, " ", at(answer, "error", "code")), "404 gone")
}

// Whoever saves a version locks the variant and then the photos. Deleting one in the other order, both would wait for
// ever.
func TestDeletingAPhotoTakesItsLocksInOrder(t *testing.T) {
	t.Parallel()
	h := newHomes(t)
	h.withSteps()
	h.send(1)
	h.want("POST", photosOf(original, ""), h.ana, place(1, version2, 1), 200)
	status, _ := h.meanwhile(`select from public.recipe_variant where id = '`+original+`' for update`,
		`select from public.photo where id = '`+shot(1)+`' for key share nowait`, "DELETE", "/v1/photos/"+shot(1), "")
	h.isText("deleted", fmt.Sprint(status, " ", places(h.now(original))), "204 ")
}

func TestLiveTellsOfPhotos(t *testing.T) {
	t.Parallel()
	h := newLiveHomes(t, nil)
	h.withSteps()
	h.send(2)
	h.want("POST", photosOf(noEggs, ""), h.ana, place(1, version1b, 1), 200)
	ioana, bogdan := h.follow(h.ioana), h.follow(h.bogdan)
	for _, c := range []struct{ method, path, body string }{
		{"POST", photosOf(original, ""), place(1, version2, 1)},
		{"POST", photosOf(original, "/move"), place(1, version2, 2)},
		{"PATCH", "/v1/photos/" + shot(1), `{"caption": "x"}`},
		{"POST", photosOf(original, "/remove"), ofPhoto(1)},
		{"PATCH", "/v1/recipes/" + anasSoup, `{"cover_photo_id": "` + shot(2) + `", "replaces": null}`},
	} {
		h.want(c.method, c.path, h.ana, c.body, 200)
		ioana.next(changedEvent("recipe"))
	}
	for _, n := range []int{1, 2} { // on a step, and a cover
		h.want("DELETE", "/v1/photos/"+shot(n), h.ana, "", 204)
		ioana.next(changedEvent("recipe"))
	}
	ioana.quiet()
	bogdan.quiet()
}
