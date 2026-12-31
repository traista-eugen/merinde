package tasks

import (
	"bufio"
	"cmp"
	"encoding/base64"
	"encoding/json"
	"errors"
	"os"
	"reflect"
	"regexp"
	"slices"
	"strings"
	"testing"

	"github.com/traista-eugen/merinde/server/internal/ai"
	"github.com/traista-eugen/merinde/server/internal/ai/aitest"
	"github.com/traista-eugen/merinde/server/internal/allergy"
)

// testdata holds every call the tests of the old TypeScript tasks made, one
// JSON object a line, under the old test's name: the input, what the provider
// answered, what was sent to it, and the result or the error. tasks.json has
// the old instructions and schemas. Where the behaviour was changed on
// purpose, the old code was changed first: stored allergens go into the prompt,
// food with a quantity of 0 doesn't, and a list says what is food. One case is
// left out: a nutrition value that isn't a number, which JSON can't hold.
//
// What Go added after that is taken off before comparing: the instructions
// fullNames, sameFood, sameSteps and sameTimes, and the references to the version
// before (withRefs, withStepRefs, noRefs, noRefFields). The steps of a recipe were texts, next to a
// total the model guessed; now each has its time (withTimes, noTimeFields). A
// receipt now says what kind each line is, and the shop's country (withKinds,
// noKinds, noKindFields), and that photos can overlap; its lines are checked by
// quantity and unit price too (withDoubts).

type recorded struct {
	Test     string
	Call     string
	Args     []json.RawMessage
	Input    json.RawMessage
	Replies  []string
	Requests []struct {
		Model     string
		Effort    string
		MaxTokens int `json:"max_tokens"`
		Language  string
		User      any
	}
	Rows  []map[string]any
	Want  any
	Error *struct{ Code, Message string }
}

func replay(t *testing.T, file string, check func(t *testing.T, r recorded)) {
	t.Helper()
	f, err := os.Open("testdata/" + file)
	if err != nil {
		t.Fatal(err)
	}
	defer f.Close()
	lines := bufio.NewScanner(f)
	lines.Buffer(nil, 1<<20)
	count := 0
	for lines.Scan() {
		count++
		var r recorded
		if err := json.Unmarshal(lines.Bytes(), &r); err != nil {
			t.Fatal(err)
		}
		t.Run(r.Test, func(t *testing.T) { check(t, r) })
	}
	if lines.Err() != nil || count == 0 {
		t.Fatalf("%d cases read, %v", count, lines.Err())
	}
}

func decode[T any](t *testing.T, raw []byte) T {
	t.Helper()
	var v T
	if err := json.Unmarshal(raw, &v); err != nil {
		t.Fatalf("%v in %.200s", err, raw)
	}
	return v
}

// plain is a value as decoded JSON, without what only Go's results have.
func plain(t *testing.T, v any) any {
	t.Helper()
	raw, err := json.Marshal(v)
	if err != nil {
		t.Fatal(err)
	}
	out := decode[any](t, raw)
	drop(out, "personId")
	return out
}

func drop(v any, keys ...string) {
	switch v := v.(type) {
	case []any:
		for _, x := range v {
			drop(x, keys...)
		}
	case map[string]any:
		for _, key := range keys {
			delete(v, key)
		}
		for _, x := range v {
			drop(x, keys...)
		}
	}
}

func same(t *testing.T, what string, got, want any) {
	t.Helper()
	if got, want := plain(t, got), plain(t, want); !reflect.DeepEqual(got, want) {
		a, b := compact(got), compact(want)
		at := 0
		for at < min(len(a), len(b)) && a[at] == b[at] {
			at++
		}
		at = max(0, at-60) // a little of what comes before the difference
		t.Errorf("%s:\n got …%.400s\nwant …%.400s", what, a[at:], b[at:])
	}
}

// --- The old inputs ---

type oldImage struct{ Type, Base64, MimeType, URL string }

// oldInput is the input of any old task.
type oldInput struct {
	Locale, HouseholdID, Today, Request, Change, Text, Focus string
	Servings                                                 float64
	IsShoppingList, PreferFavourites                         bool
	Eaters                                                   []allergy.Eater
	Pantry                                                   []oldPantry
	Missing, Avoid                                           []string
	Images                                                   []oldImage
	Candidates                                               any
	Recipe                                                   struct {
		Title, VariantName string
		Content            Content
	}
	Days         []PlanDay
	Planned      []FixedMeal
	SavedRecipes []struct {
		VariantID, Title string
		Favourite        bool
		Ingredients      []allergy.Ingredient
		Steps            []string
	}
}

type oldPantry struct {
	ProductID string   `json:"productId"`
	Name      string   `json:"name"`
	Quantity  *float64 `json:"quantity,omitempty"`
	Unit      string   `json:"unit,omitempty"`
	Level     string   `json:"level,omitempty"`
	ExpiresOn string   `json:"expiresOn,omitempty"`
}

func old(p PantryItem) oldPantry {
	return oldPantry{p.ProductID, p.Name, p.Quantity, p.Unit, p.Level, p.ExpiresOn}
}

func (in oldInput) kitchen() Kitchen {
	k := Kitchen{Locale: in.Locale, Household: in.HouseholdID, Eaters: in.Eaters, Today: in.Today}
	for _, p := range in.Pantry {
		k.Pantry = append(k.Pantry, PantryItem{p.ProductID, p.Name, p.Quantity, p.Unit, p.Level, p.ExpiresOn, nil})
	}
	return k
}

// withRefs is an old reply to an edit or variant with the fields asked for now. It says that every ingredient it
// doesn't have is removed.
func withRefs(reply string) string {
	var r map[string]any
	if json.Unmarshal([]byte(reply), &r) != nil {
		return reply // broken on purpose
	}
	list, _ := r["ingredients"].([]any)
	for _, in := range list {
		if in, ok := in.(map[string]any); ok {
			in["from_ref"] = nil
		}
	}
	r["removed"] = []string{"i1", "i2", "i3", "i4", "i5", "i6"}
	return compact(r)
}

// withStepRefs is an old reply to an edit, after withTimes, which says that every step is new.
func withStepRefs(reply string) string {
	return strings.ReplaceAll(reply, `"cook_through":false`, `"cook_through":false,"from_step":null`)
}

var (
	refInPrompt  = regexp.MustCompile(`"ref":"i\d+",`)
	stepInPrompt = regexp.MustCompile(`\{"ref":"s\d+","text":("(?:[^"\\]|\\.)*")\}`)
)

// noRefs is a request without the references in its messages.
func noRefs(body map[string]any) map[string]any {
	for _, m := range body["messages"].([]any) {
		m := m.(map[string]any)
		if text, ok := m["content"].(string); ok && m["role"] == "user" {
			m["content"] = stepInPrompt.ReplaceAllString(refInPrompt.ReplaceAllString(text, ""), "$1")
		}
	}
	return body
}

// noRefFields is a schema without the fields for them.
func noRefFields(schema any) any {
	isNew := func(name any) bool { return name == "from_ref" || name == "removed" || name == "from_step" }
	switch s := schema.(type) {
	case []any:
		for i := range s {
			s[i] = noRefFields(s[i])
		}
		return slices.DeleteFunc(s, isNew)
	case map[string]any:
		for key, value := range s {
			if s[key] = noRefFields(value); isNew(key) {
				delete(s, key)
			}
		}
	}
	return schema
}

// withTimes is an old reply with an object for every step. The times add up to the total it had.
func withTimes(reply string) string {
	var r any
	if json.Unmarshal([]byte(reply), &r) != nil {
		return reply // broken on purpose
	}
	var walk func(v any)
	walk = func(v any) {
		switch v := v.(type) {
		case []any:
			for _, x := range v {
				walk(x)
			}
		case map[string]any:
			total, ok := v["total_minutes"].(float64)
			if steps, isList := v["steps"].([]any); ok && isList {
				delete(v, "total_minutes")
				for i, text := range steps {
					minutes := 1.0
					if i == 0 {
						minutes = total - float64(len(steps)-1)
					}
					steps[i] = map[string]any{"text": text, "name": "Pas", "minutes": minutes, "hands_off": false, "during": nil, "uses": []int{}, "cook_through": false}
				}
			}
			for _, x := range v {
				walk(x)
			}
		}
	}
	walk(r)
	return compact(r)
}

// noTimeFields is a schema with texts for steps, and the total.
func noTimeFields(schema any) any {
	switch s := schema.(type) {
	case []any:
		for _, x := range s {
			noTimeFields(x)
		}
	case map[string]any:
		properties, _ := s["properties"].(map[string]any)
		if steps, ok := properties["steps"].(map[string]any); ok {
			steps["items"] = steps["items"].(map[string]any)["properties"].(map[string]any)["text"]
			properties["total_minutes"] = map[string]any{"type": "integer", "minimum": 1, "maximum": 1440}
			required := s["required"].([]any)
			s["required"] = slices.Insert(required, slices.Index(required, any("servings"))+1, any("total_minutes"))
		}
		for _, x := range s {
			noTimeFields(x)
		}
	}
	return schema
}

// withKinds is an old reply to a receipt with what is asked for now.
func withKinds(reply string) string {
	var r map[string]any
	if json.Unmarshal([]byte(reply), &r) != nil {
		return reply // broken on purpose
	}
	if shop, ok := r["shop"].(map[string]any); ok {
		shop["country"] = "RO"
	}
	list, _ := r["lines"].([]any)
	for _, line := range list {
		if line, ok := line.(map[string]any); ok {
			line["kind"] = Item
		}
	}
	return compact(r)
}

// noKinds is a receipt without that.
func noKinds(t *testing.T, r Receipt) any {
	out := plain(t, r).(map[string]any)
	drop(out["shop"], "country")
	drop(out["lines"], "kind")
	return out
}

// withDoubts is an old result where the lines are uncertain whose quantity and unit price don't give their price. The old
// samples have the same unit price on every line.
func withDoubts(r Receipt, want any) any {
	list, _ := want.(map[string]any)["lines"].([]any)
	for i, line := range r.Lines {
		off := 0.0
		if line.Discount != nil {
			off = *line.Discount
		}
		if i >= len(list) {
			break
		}
		was := list[i].(map[string]any)
		if !amountsFit(line, off) {
			was["uncertain"] = true
		}
		if was["discount"] == nil && line.Discount != nil { // now worked out from the prices
			was["discount"] = *line.Discount
		}
	}
	return want
}

// noKindFields is the schema of a receipt without that.
func noKindFields(schema any) any {
	properties := func(s any) map[string]any { return s.(map[string]any)["properties"].(map[string]any) }
	for part, name := range map[string]string{"shop": "country", "lines": "kind"} {
		s := properties(schema)[part].(map[string]any)
		if items, ok := s["items"].(map[string]any); ok {
			s = items
		}
		delete(properties(s), name)
		s["required"] = slices.DeleteFunc(s["required"].([]any), func(required any) bool { return required == name })
	}
	return schema
}

// raised are the limits that went up, as an answer with step times is longer.
var raised = map[string]int{"recipe-generate": 14_000, "recipe-edit": 8_000, "recipe-variant": 8_000, "meal-plan": 32_000}

// lowered are the efforts that went down, for time (#147).
var lowered = map[string]string{"recipe-generate": "low", "meal-plan": "low"}

// withAccents is what the gateway says about the language now.
func withAccents(old string) string {
	return strings.Replace(old, "). Keep", "), with all the accents and special letters of that language. Keep", 1)
}

func (in oldInput) source() Source {
	return Source{Title: in.Recipe.Title, VariantName: in.Recipe.VariantName, Content: in.Recipe.Content}
}

func (in oldInput) photos(t *testing.T) []ai.Part {
	var parts []ai.Part
	for _, image := range in.Images {
		data, err := base64.StdEncoding.DecodeString(image.Base64)
		if err != nil {
			t.Fatal(err)
		}
		switch image.Type {
		case "image":
			parts = append(parts, ai.Part{Image: data, Type: image.MimeType})
		default:
			parts = append(parts, ai.Part{Text: "not a photo"})
		}
	}
	return parts
}

func (in oldInput) generate() Generate {
	return Generate{Kitchen: in.kitchen(), Request: in.Request, Servings: int(in.Servings)}
}

func (in oldInput) plan() Plan {
	p := Plan{
		Kitchen: in.kitchen(), Days: in.Days, Servings: int(in.Servings), PreferFavourites: in.PreferFavourites,
		Planned: in.Planned, Avoid: in.Avoid, Request: in.Request,
	}
	for _, s := range in.SavedRecipes {
		p.Saved = append(p.Saved, SavedRecipe{
			VariantID: s.VariantID, Title: s.Title, Favourite: s.Favourite,
			Dish: allergy.Dish{Ingredients: s.Ingredients, Steps: s.Steps},
		})
	}
	return p
}

func (in oldInput) receipt(t *testing.T) ReadReceipt {
	var candidates []Candidate
	raw, _ := json.Marshal(in.Candidates)
	candidates = decode[[]Candidate](t, raw)
	return ReadReceipt{Locale: in.Locale, Household: in.HouseholdID, Photos: in.photos(t), Candidates: candidates, Today: in.Today}
}

func (in oldInput) label(t *testing.T) ReadLabel {
	return ReadLabel{Locale: in.Locale, Household: in.HouseholdID, Photos: in.photos(t), Today: in.Today, Focus: in.Focus}
}

func (in oldInput) list() ReadList {
	return ReadList{Locale: in.Locale, Household: in.HouseholdID, Text: in.Text, Today: in.Today, Shopping: in.IsShoppingList}
}

// impossible are inputs only untyped code can be given; here the compiler, or
// the database the values come from, rules them out.
var impossible = []string{
	"pantry items need", "savedRecipes need", "recipe.content needs", "recipe.variantName is required",
	"candidates must be a list", `"servings": 2.5`, `"eaters": [{"name": "Ioana"}]`,
}

// --- The old results ---

func recipeResult(r Recipe) map[string]any {
	return map[string]any{"title": r.Title, "cover": r.Cover, "content": r.Content}
}

func planResult(p Planned) map[string]any {
	meals := []any{}
	conflicts := []any{}
	for _, m := range p.Meals {
		meal := map[string]any{"date": m.Date, "meal": m.Meal, "saved": nil, "recipe": nil}
		if m.Saved != nil {
			meal["saved"] = map[string]any{"variantId": m.Saved.VariantID, "title": m.Saved.Title}
		}
		if m.New != nil {
			meal["recipe"] = recipeResult(*m.New)
		}
		uses := []oldPantry{}
		for _, item := range m.UsesPantry {
			uses = append(uses, old(item))
		}
		meal["usesPantry"] = uses
		meals = append(meals, meal)
		for _, c := range m.Conflicts {
			conflicts = append(conflicts, map[string]any{
				"where": m.Date + " " + m.Meal, "person": c.Person, "allergy": c.Allergy,
				"allergen": c.Allergen, "ingredient": c.Ingredient, "foundBy": c.FoundBy,
			})
		}
	}
	return map[string]any{"meals": meals, "missing": p.Missing, "allergyConflicts": conflicts, "uncheckedAllergies": p.Unchecked}
}

// run gives the result of an old run… call in its old shape.
func (r recorded) run(t *testing.T, g *ai.Gateway) (any, error) {
	in := decode[oldInput](t, r.Input)
	ctx := t.Context()
	checked := func(out map[string]any, a allergy.Result) map[string]any {
		out["allergyConflicts"], out["uncheckedAllergies"] = a.Conflicts, a.Unchecked
		return out
	}
	switch r.Call {
	case "runRecipeGenerate":
		out, err := in.generate().Run(ctx, g)
		return checked(map[string]any{"recipe": recipeResult(out.Recipe)}, out.Allergy), err
	case "runRecipeEdit":
		out, err := Edit{Kitchen: in.kitchen(), Recipe: in.source(), Change: in.Change}.Run(ctx, g)
		return checked(map[string]any{"content": out.Content, "changeNote": out.ChangeNote}, out.Allergy), err
	case "runRecipeVariant":
		out, err := Vary{Kitchen: in.kitchen(), Recipe: in.source(), Request: in.Request, Missing: in.Missing}.Run(ctx, g)
		return checked(map[string]any{"content": out.Content, "changeNote": out.ChangeNote, "variantName": out.Name}, out.Allergy), err
	case "runMealPlan":
		out, err := in.plan().Run(ctx, g)
		return planResult(out), err
	case "runPantryParse":
		out, err := in.list().Run(ctx, g)
		return map[string]any{"data": map[string]any{"items": out}}, err
	case "runLabelRead":
		out, err := in.label(t).Run(ctx, g)
		return map[string]any{"data": out}, err
	case "runReceiptParse":
		out, err := in.receipt(t).Run(ctx, g)
		return map[string]any{"data": noKinds(t, out)}, err
	}
	t.Fatalf("no task for %s", r.Call)
	return nil, nil
}

// lacking are errors that cost a whole plan before #152: plan_test.go has what happens now.
var lacking = []string{"the plan has no ", "reuses unknown saved recipe"}

// TestOldRuns sends the same input as the old tests did and compares every
// request, the result, the error and the usage record.
func TestOldRuns(t *testing.T) {
	old := map[string]ai.Task{}
	for _, task := range allTasks[:7] { // a plan without separate food is asked for as before
		old[task.Name] = task
	}
	for _, name := range []string{"recipe-generate", "recipe-edit", "recipe-variant", "meal-plan", "pantry-parse", "label-read", "receipt-parse"} {
		task := old[name]
		replay(t, name+".jsonl", func(t *testing.T, r recorded) {
			if !strings.HasPrefix(r.Call, "run") {
				return // TestOldCalls
			}
			if r.Error != nil {
				for _, text := range append(lacking, impossible...) {
					if strings.Contains(r.Error.Message+string(r.Input), text) {
						return
					}
				}
			}
			fake := aitest.New()
			for _, reply := range r.Replies {
				if name == "recipe-edit" || name == "recipe-variant" {
					reply = withRefs(reply)
				}
				if name == "receipt-parse" {
					reply = withKinds(reply)
				}
				reply = withTimes(reply)
				if name == "recipe-edit" {
					reply = withStepRefs(reply)
				}
				fake.Add(aitest.Chat(reply))
			}
			got, err := r.run(t, fake.Gateway(aitest.Spark))
			if r.Error != nil {
				code := r.Error.Code
				if strings.Contains(r.Error.Message, "too long") {
					code = string(ai.TooLong) // was a bad request before
				}
				var failed *ai.Error
				if !errors.As(err, &failed) || string(failed.Code) != code {
					t.Errorf("got the error %v, want %s: %s", err, r.Error.Code, r.Error.Message)
				}
			} else if err != nil {
				t.Fatal(err)
			} else {
				want, _ := r.Want.(map[string]any)
				for _, key := range []string{"provider", "model", "attempts", "usage"} {
					delete(want, key) // checked with the usage record
				}
				if name == "receipt-parse" {
					want["data"] = withDoubts(decode[Receipt](t, []byte(compact(got.(map[string]any)["data"]))), want["data"])
				}
				same(t, "result", got, want)
			}

			requests := fake.Requests()
			if len(requests) != len(r.Requests) {
				t.Fatalf("%d requests, want %d", len(requests), len(r.Requests))
			}
			for i, want := range r.Requests {
				same(t, "request", noRefs(requests[i].Body), map[string]any{
					"model": want.Model, "reasoning_effort": cmp.Or(lowered[name], want.Effort), "max_tokens": cmp.Or(raised[name], want.MaxTokens),
					"messages": []any{
						map[string]any{"role": "system", "content": task.System + "\n\n" + withAccents(want.Language)},
						map[string]any{"role": "user", "content": want.User},
					},
					"response_format": map[string]any{"type": "json_schema", "json_schema": map[string]any{
						"name": name, "strict": true, "schema": task.Schema,
					}},
				})
			}
			rows := fake.Rows()
			if len(rows) != len(r.Rows) {
				t.Fatalf("%d usage records, want %d", len(rows), len(r.Rows))
			}
			for i, want := range r.Rows {
				got := rows[i]
				same(t, "usage", map[string]any{
					"household_id": orNil(got.Household), "function": got.Function, "provider": got.Provider, "model": got.Model,
					"ok": got.OK, "duration_ms": 0, "prompt_tokens": got.PromptTokens, "completion_tokens": got.CompletionTokens,
				}, want)
			}
		})
	}
}

func orNil(text string) any {
	if text == "" {
		return nil
	}
	return text
}

// TestOldCalls covers the parts the old tests called without a provider: the
// prompts and the repairs.
func TestOldCalls(t *testing.T) {
	prompt := func(t *testing.T, call ai.Call, err error, want any) {
		if err != nil {
			t.Fatal(err)
		}
		expected := want.(map[string]any)
		if input, ok := expected["input"].(string); ok {
			same(t, "prompt", call.Input[0].Text, input)
			return
		}
		parts := expected["input"].([]any)
		if len(parts) != len(call.Input) {
			t.Fatalf("%d parts, want %d", len(call.Input), len(parts))
		}
		same(t, "prompt", call.Input[0].Text, parts[0].(map[string]any)["text"])
	}
	for _, name := range []string{"recipe-generate", "meal-plan", "pantry-parse", "label-read", "receipt-parse"} {
		replay(t, name+".jsonl", func(t *testing.T, r recorded) {
			switch r.Call {
			case "buildRecipeGeneratePrompt":
				want := r.Want.(map[string]any)
				call, refs, err := decode[oldInput](t, r.Args[0]).generate().prompt()
				prompt(t, call, err, want["call"])
				same(t, "pantry references", oldRefs(refs), want["pantryRefs"])
			case "buildMealPlanPrompt":
				want := r.Want.(map[string]any)
				call, refs, saved, err := decode[oldInput](t, r.Args[0]).plan().prompt()
				prompt(t, call, err, want["call"])
				same(t, "pantry references", oldRefs(refs), want["pantryRefs"])
				ids := map[string]any{}
				for ref, recipe := range want["savedRefs"].(map[string]any) {
					ids[ref] = recipe.(map[string]any)["variantId"]
				}
				got := map[string]any{}
				for ref, recipe := range saved {
					got[ref] = recipe.VariantID
				}
				same(t, "recipe references", got, ids)
			case "buildPantryParseCall":
				call, err := decode[oldInput](t, r.Args[0]).list().prompt()
				prompt(t, call, err, r.Want)
			case "buildLabelReadCall":
				call, err := decode[oldInput](t, r.Args[0]).label(t).prompt()
				prompt(t, call, err, r.Want)
			case "buildReceiptParseCall":
				call, err := decode[oldInput](t, r.Args[0]).receipt(t).prompt()
				prompt(t, call, err, r.Want)
			case "normalisePantryItems":
				same(t, "items", repairList(decode[[]ListItem](t, r.Args[0]), decode[string](t, r.Args[1]), false), r.Want)
			case "normaliseLabel":
				focus := ""
				if len(r.Args) > 2 {
					focus = decode[string](t, r.Args[2])
				}
				same(t, "label", believable(decode[Label](t, r.Args[0]), decode[string](t, r.Args[1]), focus), r.Want)
			case "normaliseReceipt":
				with := decode[struct {
					Today        string
					CandidateIDs []string
				}](t, r.Args[1])
				got := cleanReceipt(decode[Receipt](t, r.Args[0]), with.Today, with.CandidateIDs)
				same(t, "receipt", noKinds(t, got), withDoubts(got, r.Want))
			default:
				if !strings.HasPrefix(r.Call, "run") {
					t.Fatalf("nothing checks %s", r.Call)
				}
			}
		})
	}
}

func oldRefs(refs map[string]PantryItem) map[string]oldPantry {
	out := map[string]oldPantry{}
	for ref, item := range refs {
		out[ref] = old(item)
	}
	return out
}

func TestOldPersonalData(t *testing.T) {
	replay(t, "personal-data.jsonl", func(t *testing.T, r recorded) {
		text := decode[string](t, r.Args[0])
		switch r.Call {
		case "nonItemReason":
			var got any
			if reason := nonItemReason(text); reason != "" {
				got = reason
			}
			same(t, text, got, r.Want)
		case "scrubFreeText":
			same(t, text, scrubFreeText(text, decode[field](t, r.Args[1])), r.Want)
		default:
			t.Fatalf("nothing checks %s", r.Call)
		}
	})
}

// TestOldTasks: the instructions and the schemas are the old ones, in the same
// order of fields, which the models write in.
func TestOldTasks(t *testing.T) {
	raw, err := os.ReadFile("testdata/tasks.json")
	if err != nil {
		t.Fatal(err)
	}
	old := decode[[]struct {
		Name, System    string
		ReasoningEffort string
		MaxTokens       int
		Schema          json.RawMessage
	}](t, raw)
	// Three are new: the times, a plan with separate food, and nutrition.
	if len(old) != len(allTasks)-3 || allTasks[len(old)].Name != "recipe-times" || allTasks[len(old)+1].System != separateSystem ||
		allTasks[len(old)+2].Name != "nutrition-estimate" {
		t.Fatalf("%d tasks, want %d, recipe-times, the plan with separate food and nutrition-estimate", len(allTasks), len(old))
	}
	for i, want := range old {
		got := allTasks[i]
		system := strings.NewReplacer(weighed, "", oven, "", dishFirst, "", fullMeals, "", varied, "", packaged, "", fullNames, "", sameFood, "", sameSteps, "", sameTimes, "", shopCountry, "", lineKinds, "", overlap, "", timeRules, "- total_minutes: preparation plus cooking time.").Replace(got.System)
		if got.Name != want.Name || system != want.System || string(got.Effort) != cmp.Or(lowered[want.Name], want.ReasoningEffort) || got.MaxTokens != cmp.Or(raised[want.Name], want.MaxTokens) {
			t.Errorf("%s: the name, instructions, effort or limit differ", want.Name)
		}
		schema := noTimeFields(noRefFields(plain(t, got.Schema)))
		if want.Name == "meal-plan" { // a day can come in two pieces, or empty, since #152
			days := schema.(map[string]any)["properties"].(map[string]any)["days"].(map[string]any)
			days["maxItems"] = maxPlanDays
			days["items"].(map[string]any)["properties"].(map[string]any)["meals"].(map[string]any)["minItems"] = 1
		}
		order := slices.DeleteFunc(fieldOrder(t, compact(got.Schema)), func(name string) bool { return name == "from_ref" || name == "removed" || name == "from_step" })
		if want.Name == "receipt-parse" {
			schema = noKindFields(schema)
			order = slices.DeleteFunc(order, func(name string) bool { return name == "country" || name == "kind" })
		}
		same(t, want.Name+" schema", schema, want.Schema)
		if at := slices.Index(order, "text"); at > 0 { // the fields of a step
			order = slices.Delete(order, at, at+1+len(timeFields()))
			order = slices.Insert(order, slices.Index(order, "servings")+1, "total_minutes")
		}
		if got, want := order, fieldOrder(t, string(want.Schema)); !reflect.DeepEqual(got, want) {
			t.Errorf("%s fields:\n got %v\nwant %v", old[i].Name, got, want)
		}
	}
}

// fieldOrder lists the names under every "properties", in order.
func fieldOrder(t *testing.T, schema string) []string {
	t.Helper()
	var names []string
	var walk func(d *json.Decoder, listing bool)
	walk = func(d *json.Decoder, listing bool) {
		token, err := d.Token()
		if err != nil {
			t.Fatal(err)
		}
		open, _ := token.(json.Delim)
		if open != '{' && open != '[' {
			return
		}
		for d.More() {
			key := ""
			if open == '{' {
				token, _ := d.Token()
				key = token.(string)
				if listing {
					names = append(names, key)
				}
			}
			walk(d, key == "properties" && !listing)
		}
		_, _ = d.Token()
	}
	walk(json.NewDecoder(strings.NewReader(schema)), false)
	return names
}
