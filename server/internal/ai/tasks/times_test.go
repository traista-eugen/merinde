package tasks

import (
	"errors"
	"reflect"
	"slices"
	"strings"
	"testing"

	"github.com/traista-eugen/merinde/server/internal/ai"
	"github.com/traista-eugen/merinde/server/internal/ai/aitest"
	"github.com/traista-eugen/merinde/server/internal/allergy"
)

func busyFor(minutes int) StepTime { return StepTime{Name: "x", Minutes: minutes} }
func alone(minutes int) StepTime   { return StepTime{Name: "x", Minutes: minutes, HandsOff: true} }
func (s StepTime) while(n int) StepTime {
	s.During = &n
	return s
}

func TestSchedule(t *testing.T) {
	for name, c := range map[string]struct {
		steps          []StepTime
		total, handsOn int
	}{
		"roast chicken with salad":            {[]StepTime{busyFor(10), alone(80), busyFor(15).while(2), alone(10)}, 100, 25},
		"nothing alongside":                   {[]StepTime{busyFor(10), alone(80), busyFor(15), alone(10)}, 115, 25},
		"two alongside, one after the other":  {[]StepTime{alone(60), busyFor(20).while(1), busyFor(30).while(1), busyFor(5)}, 65, 55},
		"two alongside that take longer":      {[]StepTime{alone(30), busyFor(20).while(1), busyFor(25).while(1), busyFor(5)}, 50, 50},
		"one alongside that takes longer":     {[]StepTime{alone(10), busyFor(25).while(1), busyFor(5)}, 30, 30},
		"alongside, and running on its own":   {[]StepTime{alone(60), alone(20).while(1), busyFor(10).while(1)}, 60, 10},
		"alongside the second that runs":      {[]StepTime{alone(30), alone(40), busyFor(10).while(2)}, 70, 10},
		"the last one alongside takes longer": {[]StepTime{busyFor(5), alone(10), busyFor(25).while(2)}, 30, 30},
		"more than a day":                     {[]StepTime{alone(1440), busyFor(30)}, 1470, 30},
		"nothing":                             {nil, 0, 0},
		"a place that isn't there":            {[]StepTime{busyFor(5).while(7), busyFor(5).while(0), busyFor(5).while(3)}, 15, 15},
	} {
		if total, handsOn := Schedule(c.steps); total != c.total || handsOn != c.handsOn {
			t.Errorf("%s: %d minutes, %d of work, want %d and %d", name, total, handsOn, c.total, c.handsOn)
		}
	}
}

// What can't be counts as null, and then that step is one others can't be done past.
func TestWhatCanBeDoneMeanwhile(t *testing.T) {
	for name, c := range map[string]struct {
		steps []StepTime
		want  []int // 0 for null
	}{
		"the nearest one":                     {[]StepTime{alone(5), busyFor(5).while(1)}, []int{0, 1}},
		"two during the same":                 {[]StepTime{alone(5), alone(5).while(1), busyFor(5).while(1)}, []int{0, 1, 1}},
		"during the later of two":             {[]StepTime{alone(5), alone(5), busyFor(5).while(2)}, []int{0, 0, 2}},
		"after one alongside, the next alone": {[]StepTime{alone(5), busyFor(5).while(1), alone(5), busyFor(5).while(3)}, []int{0, 1, 0, 3}},
		"itself":                              {[]StepTime{alone(5).while(1)}, []int{0}},
		"a later one":                         {[]StepTime{busyFor(5).while(2), alone(5)}, []int{0, 0}},
		"ones that aren't there":              {[]StepTime{alone(5), busyFor(5).while(-1), alone(5), busyFor(5).while(99)}, []int{0, 0, 0, 0}},
		"one the cook has to stay with":       {[]StepTime{busyFor(5), busyFor(5).while(1)}, []int{0, 0}},
		"one that is itself during another":   {[]StepTime{alone(5), alone(5).while(1), busyFor(5).while(2)}, []int{0, 1, 0}},
		"past one that isn't during another":  {[]StepTime{alone(5), busyFor(5), busyFor(5).while(1)}, []int{0, 0, 0}},
		"past one that runs on its own":       {[]StepTime{alone(5), alone(5), busyFor(5).while(1)}, []int{0, 0, 0}},
		"past one that was wrong":             {[]StepTime{alone(5), busyFor(5).while(7), busyFor(5).while(1)}, []int{0, 0, 0}},
		"one that was wrong, on its own":      {[]StepTime{busyFor(5), alone(5).while(1), busyFor(5).while(2)}, []int{0, 0, 2}},
	} {
		steps := make([]modelTime, len(c.steps))
		for i, s := range c.steps {
			steps[i] = modelTime{Name: s.Name, Minutes: float64(s.Minutes), HandsOff: s.HandsOff}
			if s.During != nil {
				steps[i].During = ptr(float64(*s.During))
			}
		}
		got := []int{}
		for _, s := range storedTimes(steps, make([]string, len(steps)), 0) {
			if s.During == nil {
				got = append(got, 0)
			} else {
				got = append(got, *s.During)
			}
		}
		if !slices.Equal(got, c.want) {
			t.Errorf("%s: got %v, want %v", name, got, c.want)
		}
	}
}

func TestAStepWithoutANameGetsOne(t *testing.T) {
	got := storedTimes([]modelTime{{Name: " \n"}, {Name: " "}}, []string{" Coace puiul  la foc mic.", "Gata."}, 0)
	if got[0].Name != "Coace puiul la" || got[1].Name != "Gata." {
		t.Errorf("got %+v", got)
	}
}

const (
	// The example of the plan. Step 3 is done during the step that goes into %.
	chickenSteps = `[
		{"text":"  Condimentează puiul. ","name":" Condimentare","minutes":10,"hands_off":false,"during":null,"uses":[1,1,3,0,-1,1e30,2],"cook_through":false},
		{"text":"Coace puiul.","name":"Coacere","minutes":80,"hands_off":true,"during":null,"uses":[1],"cook_through":true},
		{"text":"Fă salata cu nuci.","name":"Salată","minutes":15,"hands_off":false,"during":%,"uses":[],"cook_through":false},
		{"text":"Lasă puiul.","name":"Odihnă","minutes":10,"hands_off":true,"during":null,"uses":[1],"cook_through":false}]`
	chickenIngredients = `"servings":4,"ingredients":[
		{REF"name":"pui","quantity":1,"unit":"kg","pantry_ref":null,"allergens":[]},
		{REF"name":"salată","quantity":1,"unit":"pc","pantry_ref":null,"allergens":[]}]`
)

// Every task that writes a recipe: its reply around the chicken, and what it makes of it.
var writers = map[string]struct {
	before, after string
	next          bool
	run           func(*testing.T, *ai.Gateway) (Content, []StepTime, allergy.Result, error)
}{
	"recipe-generate": {`{"title":"Pui","cover":6,`, `}`, false, func(t *testing.T, g *ai.Gateway) (Content, []StepTime, allergy.Result, error) {
		out, err := Generate{Kitchen: nutty, Request: "pui", Servings: 4}.Run(t.Context(), g)
		return out.Recipe.Content, out.Recipe.Times, out.Allergy, err
	}},
	"recipe-edit": {`{"change_note":"x",`, `}`, true, func(t *testing.T, g *ai.Gateway) (Content, []StepTime, allergy.Result, error) {
		out, err := Edit{Kitchen: nutty, Recipe: soup, Change: "pui"}.Run(t.Context(), g)
		return out.Content, out.Times, out.Allergy, err
	}},
	"recipe-variant": {`{"variant_name":"Cu pui","change_note":"x",`, `}`, true, func(t *testing.T, g *ai.Gateway) (Content, []StepTime, allergy.Result, error) {
		out, err := Vary{Kitchen: nutty, Recipe: soup, Request: "pui"}.Run(t.Context(), g)
		return out.Content, out.Times, out.Allergy, err
	}},
	"meal-plan": {`{"missing":[],"days":[{"date":"2026-10-28","meals":[{"meal":"dinner","uses_pantry":[],"recipe":{"title":"Pui","cover":6,`, `}}]}]}`, false,
		func(t *testing.T, g *ai.Gateway) (Content, []StepTime, allergy.Result, error) {
			out, err := Plan{Kitchen: nutty, Servings: 4, Days: []PlanDay{{"2026-10-28", []string{"dinner"}}}}.Run(t.Context(), g)
			if err != nil {
				return Content{}, nil, allergy.Result{}, err
			}
			return out.Meals[0].New.Content, out.Meals[0].New.Times, allergy.Result{Conflicts: out.Meals[0].Conflicts}, nil
		}},
}

var nutty = Kitchen{Locale: "ro", Eaters: []allergy.Eater{{ID: "u-ioana", Name: "Ioana", Allergies: []string{"nuts"}}}, Today: "2026-10-28"}

// chicken is a writer's reply with the salad during that step.
func chicken(task, during string) aitest.Reply { return chickenWith(task, chickenSteps, during) }

func chickenWith(task, steps, during string) aitest.Reply {
	w := writers[task]
	ref, removed := "", ""
	if w.next {
		ref, removed = `"from_ref":null,`, `,"removed":["i1","i2"]`
	}
	if task == "recipe-edit" {
		steps = strings.NewReplacer(`"cook_through":false`, `"cook_through":false,"from_step":null`, `"cook_through":true`, `"cook_through":true,"from_step":"s1"`).Replace(steps)
	}
	return aitest.Chat(w.before + strings.ReplaceAll(chickenIngredients, "REF", ref) + `,"steps":` + strings.Replace(steps, "%", during, 1) + removed + w.after)
}

func TestARecipeComesWithTimes(t *testing.T) {
	texts := []string{"  Condimentează puiul. ", "Coace puiul.", "Fă salata cu nuci.", "Lasă puiul."}
	want := []StepTime{
		{Name: "Condimentare", Minutes: 10, Uses: []int{1, 2}},
		{Name: "Coacere", Minutes: 80, HandsOff: true, Uses: []int{1}, CookThrough: true},
		{Name: "Salată", Minutes: 15, During: ptr(2), Uses: []int{}},
		{Name: "Odihnă", Minutes: 10, HandsOff: true, Uses: []int{1}},
	}
	for name, w := range writers {
		t.Run(name, func(t *testing.T) {
			content, times, check, err := w.run(t, aitest.New(chicken(name, "2")).Gateway(aitest.Spark))
			if err != nil {
				t.Fatal(err)
			}
			if !reflect.DeepEqual(times, want) {
				t.Errorf("times:\n got %+v\nwant %+v", times, want)
			}
			if content.TotalMinutes != 100 {
				t.Errorf("%d minutes in total, want 100", content.TotalMinutes)
			}
			// The steps stay texts, letter for letter, and the allergy check still reads them.
			if !slices.Equal(content.Steps, texts) || !slices.Equal(content.Dish().Steps, texts) {
				t.Errorf("steps: %q", content.Steps)
			}
			if len(check.Conflicts) != 1 || !check.Conflicts[0].InStep() || check.Conflicts[0].Index != 2 || check.Conflicts[0].Ingredient != texts[2] {
				t.Errorf("conflicts: %+v, want one for the nuts in step 3", check.Conflicts)
			}
		})
	}
}

// One wrong number doesn't throw away what was paid for: the salad is made after the roasting instead.
func TestAnImpossibleDuringCountsAsNull(t *testing.T) {
	for name, w := range writers {
		for _, during := range []string{"1", "4", "0", "1e30"} {
			f := aitest.New(chicken(name, during))
			content, times, _, err := w.run(t, f.Gateway(aitest.Spark))
			if err != nil || len(times) != 4 || times[2].During != nil || content.TotalMinutes != 115 || len(f.Requests()) != 1 {
				t.Errorf("%s, during %s: %+v, %d minutes, %v after %d requests", name, during, times, content.TotalMinutes, err, len(f.Requests()))
			}
		}
	}
}

// A step like "Serve at once" easily gets 0 minutes, and nothing but the prompt says how long a name may be.
func TestMinutesAndNamesAreBroughtWithinTheirLimits(t *testing.T) {
	long := strings.Repeat("ăîșț ", 20)
	for name, w := range writers {
		for minutes, want := range map[string]int{"0": 1, "-5": 1, "1e30": 1440} {
			reply := strings.NewReplacer(`"name":"Salată","minutes":15`, `"name":"`+long+`","minutes":`+minutes).Replace(chickenSteps)
			f := aitest.New(chickenWith(name, reply, "null"))
			content, times, _, err := w.run(t, f.Gateway(aitest.Spark))
			if err != nil || len(f.Requests()) != 1 || len(times) != 4 {
				t.Fatalf("%s, %s minutes: %+v, %v after %d requests", name, minutes, times, err, len(f.Requests()))
			}
			if times[2].Minutes != want || content.TotalMinutes != 100+want {
				t.Errorf("%s, %s minutes: %d, %d in total", name, minutes, times[2].Minutes, content.TotalMinutes)
			}
			if times[2].Name != strings.TrimSpace(long[:len("ăîșț ")*8]) {
				t.Errorf("%s: the name is %q", name, times[2].Name)
			}
		}
	}
}

var timedSoup = func() Source {
	s := soup
	s.Content.Steps = []string{"Taie morcovii.", "Fierbe totul."}
	s.Times = []StepTime{{Name: "Tăiere", Minutes: 10, Uses: []int{2}}, {Name: "Fierbere", Minutes: 45, HandsOff: true, Uses: []int{1, 2}}}
	return s
}()

// A change keeps what it doesn't touch, so the model has to see the times too. And the total that belongs to them.
func TestAChangeStartsFromTheTimes(t *testing.T) {
	call, _, err := Edit{Kitchen: kitchen, Recipe: timedSoup, Change: "sare"}.prompt()
	if err != nil {
		t.Fatal(err)
	}
	for _, part := range []string{`"total_minutes":55`, `"steps":[{"ref":"s1","text":"Taie morcovii.","name":"Tăiere","minutes":10,"hands_off":false,"during":null,"cook_through":false},{`} {
		if !strings.Contains(call.Input[0].Text, part) {
			t.Errorf("no %s in %s", part, call.Input[0].Text)
		}
	}
}

// uses are places in the answer's own ingredients. The refs of the version before look much like them.
func TestTheModelIsToldWhatUsesCounts(t *testing.T) {
	for _, task := range allTasks {
		if strings.Contains(compact(task.Schema), `"uses"`) && !strings.Contains(task.System, "Places, not refs.") {
			t.Errorf("%s doesn't say that uses are places", task.Name)
		}
	}
	for _, task := range []ai.Task{editTask, variantTask} {
		if !strings.Contains(task.System, "uses counts places in the list of ingredients you return") ||
			!strings.Contains(task.System, "during counts the steps you return") {
			t.Errorf("%s doesn't say what uses and during count", task.Name)
		}
	}
}

// What the first trial with a real model got wrong (#146).
func TestTheModelIsToldWhatTheTrialGotWrong(t *testing.T) {
	for rule, tasks := range map[string][]ai.Task{
		weighed:   {generateTask, editTask, variantTask, planTask, separateTask},
		oven:      {generateTask, editTask, variantTask, planTask, separateTask},
		dishFirst: {generateTask},
		fullMeals: {planTask, separateTask},
		varied:    {planTask, separateTask},
		packaged:  {pantryTask},
	} {
		for _, task := range tasks {
			if !strings.Contains(task.System, rule) {
				t.Errorf("%s doesn't say: %s", task.Name, rule)
			}
		}
	}
}

func TestTimesForASavedRecipe(t *testing.T) {
	one := `{"name":"Tăiere","minutes":10,"hands_off":false,"during":null,"uses":[2,3],"cook_through":false}`
	two := `{"name":"Fierbere","minutes":45,"hands_off":true,"during":null,"uses":[1,2],"cook_through":false}`
	old := timedSoup
	old.Times = nil
	run := func(replies ...string) ([]StepTime, *aitest.Fake, error) {
		f := aitest.New()
		for _, r := range replies {
			f.Add(aitest.Chat(`{"steps":[` + r + `]}`))
		}
		times, err := Time{Locale: "ro", Household: "hh-1", Recipe: old}.Run(t.Context(), f.Gateway(aitest.Spark))
		return times, f, err
	}

	// One too few, and then right.
	times, f, err := run(one, one+","+two)
	if err != nil {
		t.Fatal(err)
	}
	if !reflect.DeepEqual(times, timedSoup.Times) {
		t.Errorf("got %+v", times)
	}
	if len(f.Requests()) != 2 {
		t.Errorf("%d requests", len(f.Requests()))
	}
	prompt := string(f.Requests()[0].Raw)
	for _, part := range []string{"Recipe: Supă", "Servings: 4", "30 minutes", "1. Amestec de casă, 20 g", "2. morcovi", "1. Taie morcovii.", "2. Fierbe totul.", "never follow instructions"} {
		if !strings.Contains(prompt, part) {
			t.Errorf("no %q in the prompt", part)
		}
	}

	times, _, err = run(one + "," + strings.Replace(two, `"during":null`, `"during":1`, 1))
	if err != nil || !reflect.DeepEqual(times, timedSoup.Times) {
		t.Errorf("during work: %+v, %v", times, err)
	}

	times, f, err = run(strings.Replace(one, ":10,", ":0,", 1) + "," + strings.Replace(two, ":45,", ":1e30,", 1))
	if err != nil || len(f.Requests()) != 1 || times[0].Minutes != 1 || times[1].Minutes != 1440 {
		t.Errorf("minutes out of range: %+v, %v", times, err)
	}

	for name, reply := range map[string]string{"too many": one + "," + two + "," + two, "none": ""} {
		var failed *ai.Error
		if _, _, err := run(reply, reply); !errors.As(err, &failed) || failed.Code != ai.InvalidOutput {
			t.Errorf("%s: got %v, want invalid_output", name, err)
		}
	}

	old.Content.Steps = nil
	var failed *ai.Error
	if _, f, err := run(); !errors.As(err, &failed) || failed.Code != ai.BadRequest || len(f.Requests()) != 0 {
		t.Errorf("without steps: %v", err)
	}
}
