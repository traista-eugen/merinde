package ai

import (
	"regexp"
	"slices"
)

// Provider is a company whose models the gateway can ask.
type Provider string

const (
	Anthropic Provider = "anthropic"
	OpenAI    Provider = "openai"
	Gemini    Provider = "gemini"
	Meta      Provider = "meta"
)

// Providers lists them in the order the admin website shows.
var Providers = []Provider{Anthropic, OpenAI, Gemini, Meta}

// Model is a model an admin can choose.
type Model struct {
	ID    string `json:"id"`
	Label string `json:"label"`
	Price Price  `json:"price"`
	// Effort is the least this model thinks, whatever the task says; "" when the task decides. Only a check that needs
	// no thought (Minimal) stays as it is.
	Effort Effort `json:"-"`
}

// Price is in USD per million tokens, standard paid tier.
type Price struct {
	Input  float64 `json:"input"`
	Output float64 `json:"output"`
}

// ProviderInfo is what the gateway knows about a provider.
type ProviderInfo struct {
	Label string
	// Models: the first is what a new provider starts with. All read photos.
	Models []Model
	// Setting is the server setting with the key used when none was saved on
	// the admin website.
	Setting string
}

// Catalogue is everything an admin can choose from; the gateway refuses any
// other model.
var Catalogue = map[Provider]ProviderInfo{
	Anthropic: {Label: "Anthropic", Setting: "MERINDE_ANTHROPIC_API_KEY", Models: []Model{
		{"claude-haiku-5-5", "Claude Haiku 5.5", Price{0.10, 0.50}, ""},
		{"claude-sonnet-5-6", "Claude Sonnet 5.6", Price{2, 10}, ""},
	}},
	OpenAI: {Label: "OpenAI", Setting: "MERINDE_OPENAI_API_KEY", Models: []Model{
		{"gpt-6-luna", "GPT-6 Luna", Price{0.10, 0.50}, ""},
		{"gpt-6.1-terra", "GPT-6.1 Terra", Price{1, 5}, ""},
	}},
	Gemini: {Label: "Gemini", Setting: "MERINDE_GEMINI_API_KEY", Models: []Model{
		{"gemini-3.5-flash-lite", "Gemini 3.5 Flash-Lite", Price{0.30, 2.50}, ""},
		{"gemini-3.1-flash-lite", "Gemini 3.1 Flash-Lite", Price{0.25, 1.50}, ""},
	}},
	Meta: {Label: "Meta", Setting: "MERINDE_META_API_KEY", Models: []Model{
		{"muse-spark-1.3", "Muse Spark 1.3", Price{1.25, 4.25}, ""},
		// With less effort it put gluten in plans for someone who can't have any (docs/ai-models.md).
		{"muse-ember-1.1", "Muse Ember 1.1", Price{0.07, 0.35}, High},
	}},
}

// AudioModel is for audio only: Spark 1.3 doesn't fully support audio yet, and
// the others aren't set up for it.
const AudioModel = "muse-spark-1.2"

// defaultOrder: without settings from the admin website, the first of these
// with a key in the server's settings is the primary. Gemini isn't here: its
// terms exclude apps likely to be used by under-18s, so only an admin can turn
// it on.
var defaultOrder = []Provider{Anthropic, OpenAI, Meta}

// TaskGroups is what an admin can send to a different provider, and the tasks
// behind it.
var TaskGroups = map[string][]string{
	"recipes":     {"recipe-generate", "recipe-edit", "recipe-variant", "recipe-times", "nutrition-estimate"},
	"meal-plans":  {"meal-plan"},
	"pantry-text": {"pantry-parse"},
	"receipts":    {"receipt-parse"},
	"labels":      {"label-read"},
}

func groupOf(task string) string {
	for group, tasks := range TaskGroups {
		if slices.Contains(tasks, task) {
			return group
		}
	}
	return ""
}

// DefaultModel is what a provider runs on until an admin picks another.
func DefaultModel(p Provider) string { return Catalogue[p].Models[0].ID }

// IsListed says whether an admin can choose this model.
func IsListed(p Provider, model string) bool {
	return slices.ContainsFunc(Catalogue[p].Models, func(m Model) bool { return m.ID == model })
}

var efforts = []Effort{"", Minimal, Low, Medium, High, XHigh, Max}

// thinking is how much a model thinks about a task and how long its answer may be. Thinking shares that length, so a
// model that has to think more gets twice as much.
func thinking(p Provider, model string, task Task) (Effort, int) {
	for _, m := range Catalogue[p].Models {
		if m.ID == model && task.Effort != Minimal && slices.Index(efforts, m.Effort) > slices.Index(efforts, task.Effort) {
			return m.Effort, 2 * task.MaxTokens
		}
	}
	return task.Effort, task.MaxTokens
}

// modelFor is the model that gets this input, or "" when the provider can't
// take it: audio goes only to Meta's Spark 1.2.
func modelFor(p Provider, model string, audio bool) string {
	switch {
	case !audio:
		return model
	case p == Meta:
		return AudioModel
	}
	return ""
}

var contributor = regexp.MustCompile(`(?i)contributor`)

// allowModel is the last check before a request leaves. It refuses any
// -contributor model, because Meta may train on what we send to that tier and
// we send family receipts and pantry data (decision 0003), and any model that
// isn't in the catalogue.
func allowModel(p Provider, model string, audio bool) error {
	if contributor.MatchString(model) {
		return failure(ModelRefused,
			"model %q is the -contributor tier, which Meta may train on; Merinde never uses it (decision 0003)", model)
	}
	if audio && p == Meta && model == AudioModel || !audio && IsListed(p, model) {
		return nil
	}
	kind := "text and image"
	if audio {
		kind = "audio"
	}
	return failure(Config, "model %q isn't allowed for %s input on %s (decision 0008)", model, kind, Catalogue[p].Label)
}
