package ai

import (
	"bytes"
	"context"
	"encoding/json"
	"errors"
	"io"
	"log/slog"
	"net/http"
	"regexp"
	"strings"
	"time"

	"golang.org/x/text/language"
	"golang.org/x/text/language/display"
)

const (
	// primaryAttempts is the primary's first try plus one more when the answer
	// doesn't match the schema.
	primaryAttempts = 2
	// totalTime is for all attempts together. A plan for a week needs it.
	totalTime = 120 * time.Second
	// shareBeforeBackup: a provider with another one behind it stops here, so
	// the next has time to answer.
	shareBeforeBackup = 0.6
	// minShareLeft: with less of the time left, a backup isn't worth starting.
	minShareLeft = 0.05
	// usageTime is the longest a usage record may hold up an answer.
	usageTime = 5 * time.Second
	// maxAnswer is far above the longest answer a task allows.
	maxAnswer = 4 << 20
	maxImages = 50
)

// PrimaryTime is what a primary with a backup gets for its answer, a second
// attempt included.
const PrimaryTime = totalTime * 6 / 10

// TotalTime is the longest a task can take.
const TotalTime = totalTime

// Effort is how much a model thinks before it answers.
type Effort string

const (
	Minimal Effort = "minimal"
	Low     Effort = "low"
	Medium  Effort = "medium"
	High    Effort = "high"
	XHigh   Effort = "xhigh"
	Max     Effort = "max"
)

// Task is one kind of work for a model.
type Task struct {
	// Name is in ai_usage.function and goes along as the schema's name.
	Name string
	// System has the fixed instructions. They stay the same between calls, so
	// the provider's prompt cache hits.
	System string
	// Schema is the shape of the answer.
	Schema *Schema
	// Effort may be empty: the model chooses.
	Effort Effort
	// MaxTokens caps thinking plus answer. An answer cut off here fails
	// without a second try, so leave room for thinking. 0: no cap of ours.
	MaxTokens int
}

// Part is a piece of the input: a text, a photo or a recording.
type Part struct {
	Text string
	// Image is a JPEG, PNG, WebP or GIF, and Type its MIME type. No HEIC: the
	// app converts photos first.
	Image []byte
	// Audio is a recording, and Type "wav" or "mp3".
	Audio []byte
	Type  string
}

// Text is an input of just a text.
func Text(text string) []Part { return []Part{{Text: text}} }

// Call is one use of a task.
type Call struct {
	// Locale is the app's language, e.g. "ro" or "en-GB" (decision 0006).
	Locale string
	Input  []Part
	// Household goes in the usage record; "" for calls outside a household.
	Household string
}

// Result is a checked answer.
type Result[T any] struct {
	Data     T
	Provider Provider
	Model    string
	// Attempts is over all providers.
	Attempts int
	// Tokens are over all attempts; nil if any answer had no count.
	PromptTokens     *int
	CompletionTokens *int
}

// Target is a provider that can answer, with its model and key.
type Target struct {
	Provider Provider
	Model    string
	Key      string
}

// Usage is one row of ai_usage.
type Usage struct {
	Household string
	Function  string
	Provider  Provider
	Model     string
	// OK is false when the call gave no usable answer.
	OK               bool
	Duration         time.Duration
	PromptTokens     *int
	CompletionTokens *int
}

// Gateway asks the providers.
type Gateway struct {
	// Targets finds the providers for a task, the primary first.
	Targets func(ctx context.Context, task string) []Target
	// Record stores what a call cost. It must stop when its context ends.
	Record func(ctx context.Context, u Usage) error
	Log    *slog.Logger
	// Transport is http.DefaultTransport unless a test sets it.
	Transport http.RoundTripper
	// FakeURL sends every request to a made-up provider on this computer
	// instead, for trying the server without keys. Never set on a server.
	FakeURL string

	// For key tests and tests; 0 means the usual ones.
	Time       time.Duration
	Attempts   int
	RecordTime time.Duration
}

// Only is this gateway for one provider, with its own time limit and number of
// attempts.
func (g *Gateway) Only(t Target, limit time.Duration, attempts int) *Gateway {
	c := *g
	c.Targets = func(context.Context, string) []Target { return []Target{t} }
	c.Time, c.Attempts = limit, attempts
	return &c
}

// Limit is the longest a task can take here.
func (g *Gateway) Limit() time.Duration {
	if g.Time > 0 {
		return g.Time
	}
	return totalTime
}

// Within is this gateway with another time limit, for work that takes a second request.
func (g *Gateway) Within(limit time.Duration) *Gateway {
	c := *g
	c.Time = limit
	return &c
}

// Run does one task on the primary provider and returns its answer, checked
// against the task's schema. The primary gets a second try when its answer
// doesn't match, but not when it was cut off. If it still has no valid answer,
// is down or refuses the key, each backup gets one try while there is time.
// Every call to a provider is recorded, failed ones too.
//
// The caller vouches that T matches the task's schema.
func Run[T any](ctx context.Context, g *Gateway, task Task, call Call) (Result[T], error) {
	var result Result[T]
	raw, answer, err := g.run(ctx, task, call)
	if err != nil {
		return result, err
	}
	if err := json.Unmarshal(raw, &result.Data); err != nil {
		return result, failure(Config, "task %s: the answer doesn't fit its Go type", task.Name)
	}
	result.Provider, result.Model, result.Attempts = answer.target.Provider, answer.target.Model, answer.attempts
	result.PromptTokens, result.CompletionTokens = answer.prompt, answer.completion
	return result, nil
}

type answered struct {
	target             Target
	attempts           int
	prompt, completion *int
}

func (g *Gateway) run(ctx context.Context, task Task, call Call) ([]byte, answered, error) {
	total := answered{prompt: new(int), completion: new(int)}
	if err := checkTask(task); err != nil {
		return nil, total, err
	}
	audio, err := checkInput(call.Input)
	if err != nil {
		return nil, total, err
	}
	instruction, err := languageInstruction(call.Locale)
	if err != nil {
		return nil, total, err
	}
	targets, err := g.usable(ctx, task, audio)
	if err != nil {
		return nil, total, err
	}

	limit := g.Limit()
	deadline := time.Now().Add(limit)
	var first error
	for i, target := range targets {
		left := time.Until(deadline)
		if i > 0 && left < time.Duration(float64(limit)*minShareLeft) {
			break
		}
		attempts := 1
		if i == 0 {
			if attempts = g.Attempts; attempts == 0 {
				attempts = primaryAttempts
			}
		}
		if i < len(targets)-1 {
			left = time.Duration(float64(left) * shareBeforeBackup)
		}
		total.target = target
		effort, maxTokens := thinking(target.Provider, target.Model, task)
		r := request{
			name: task.Name, model: target.Model, input: call.Input, schema: task.Schema,
			effort: effort, maxTokens: maxTokens,
			// Fixed text first, so repeated calls pay the cached input rate.
			system: task.System + "\n\n" + instruction,
		}
		data, err := g.ask(ctx, r, target, audio, attempts, left, call.Household, &total)
		if err == nil {
			return data, total, nil
		}
		if first == nil {
			first = err // it says why a backup was needed at all
		}
		// A refused model must never be worked around quietly. Input that is
		// bad for every provider was refused above, so a BadRequest here is
		// about this provider only: Gemini and a photo that is too big.
		var failed *Error
		if !errors.As(err, &failed) || failed.Code == ModelRefused || ctx.Err() != nil {
			return nil, total, err
		}
		if failed.Code == Refused {
			first = err // when nobody answers, this says most: trying again won't help
		}
		if i < len(targets)-1 {
			g.Log.WarnContext(ctx, "ai: trying the next provider", "task", task.Name,
				"provider", target.Provider, "next", targets[i+1].Provider, "error", failed.LogText())
		}
	}
	return nil, total, first
}

// usable finds the providers that have a key and can read this input, with the
// model each will use.
func (g *Gateway) usable(ctx context.Context, task Task, audio bool) ([]Target, error) {
	var usable []Target
	keys := false
	for _, t := range g.Targets(ctx, task.Name) {
		if t.Key == "" {
			continue
		}
		keys = true
		if t.Model = modelFor(t.Provider, t.Model, audio); t.Model != "" || !audio {
			usable = append(usable, t)
		}
	}
	switch {
	case usable != nil:
		return usable, nil
	case keys:
		return nil, failure(Config, "task %s: no AI provider in use takes audio", task.Name)
	}
	return nil, failure(Config, "no AI provider has a key")
}

// ask asks one provider, up to a number of times, for an answer that fits the
// schema.
func (g *Gateway) ask(
	ctx context.Context, r request, target Target, audio bool, attempts int, limit time.Duration,
	household string, total *answered,
) ([]byte, error) {
	if err := allowModel(target.Provider, r.model, audio); err != nil {
		return nil, err
	}
	content, err := adapters[target.Provider].build(r)
	if err != nil {
		return nil, err
	}
	body, err := marshal(content)
	if err != nil {
		return nil, failure(Config, "task %s can't be written as JSON", r.name)
	}
	calls, cancel := context.WithTimeout(ctx, limit)
	defer cancel()
	for attempt := 1; ; attempt++ {
		started := time.Now()
		answer, err := g.post(calls, body, target, limit)
		var data []byte
		if err == nil && answer.problem == "" {
			data, answer.problem = checkReply(answer.text, r.schema, adapters[target.Provider].fixCase)
			answer.retry = true
		}
		total.attempts++
		if err == nil { // a call without an answer used no tokens we know of
			total.prompt, total.completion = sum(total.prompt, answer.promptTokens), sum(total.completion, answer.completionTokens)
		}
		g.record(ctx, Usage{
			Household: household, Function: r.name, Provider: target.Provider, Model: r.model,
			OK: data != nil, Duration: time.Since(started),
			PromptTokens: answer.promptTokens, CompletionTokens: answer.completionTokens,
		})
		if err != nil {
			return nil, err
		}
		if data != nil {
			return data, nil
		}
		if !answer.retry || attempt >= attempts {
			word := "attempts"
			if attempt == 1 {
				word = "attempt"
			}
			code := InvalidOutput
			if answer.refused {
				code = Refused
			}
			return nil, failure(code, "%s: invalid reply after %d %s: %s", r.name, attempt, word, answer.problem)
		}
		g.Log.WarnContext(ctx, "ai: invalid reply", "task", r.name, "provider", target.Provider,
			"attempt", attempt, "problem", answer.problem)
	}
}

func sum(a, b *int) *int {
	if a == nil || b == nil {
		return nil
	}
	n := *a + *b
	return &n
}

// post is the only place that sends a request to an AI provider.
func (g *Gateway) post(ctx context.Context, body []byte, target Target, limit time.Duration) (reply, error) {
	provider := adapters[target.Provider]
	api := "the " + Catalogue[target.Provider].Label + " API"
	failed := func(what string) error {
		if ctx.Err() != nil {
			return failure(Timeout, "%s didn't answer within %s", api, limit.Round(time.Millisecond))
		}
		return failure(Upstream, "%s", what)
	}
	url := provider.url
	if g.FakeURL != "" {
		url = g.FakeURL + "/" + string(target.Provider)
	}
	req, err := http.NewRequestWithContext(ctx, http.MethodPost, url, bytes.NewReader(body))
	if err != nil {
		return reply{}, failure(Config, "%s has a bad address", api)
	}
	req.Header.Set("Content-Type", "application/json")
	for name, value := range provider.auth(target.Key) {
		req.Header.Set(name, value)
	}
	client := http.Client{
		Transport: g.Transport,
		// A redirect would take the key and the prompt somewhere else.
		CheckRedirect: func(*http.Request, []*http.Request) error { return http.ErrUseLastResponse },
	}
	// The errors of this call can hold the address, never the key; still, only
	// our own words go on.
	res, err := client.Do(req)
	if err != nil {
		return reply{}, failed("couldn't reach " + api)
	}
	defer res.Body.Close()
	answer, err := io.ReadAll(io.LimitReader(res.Body, maxAnswer))
	if res.StatusCode != http.StatusOK {
		e := failure(Upstream, "%s returned HTTP %d", api, res.StatusCode)
		e.Status = res.StatusCode
		// A refused key can come back in the message, sometimes partly masked.
		if res.StatusCode != http.StatusUnauthorized && res.StatusCode != http.StatusForbidden {
			details := strings.ReplaceAll(string(answer), target.Key, "[key]")
			e.Details = details[:min(len(details), 1000)]
			e.Kind = errorKind(answer)
		}
		return reply{}, e
	}
	if err != nil {
		return reply{}, failed("couldn't read the answer of " + api)
	}
	out, err := provider.read(answer)
	if err != nil {
		return reply{}, failure(Upstream, "%s returned a body that isn't what we expect", api)
	}
	return out, nil
}

var kindFormat = regexp.MustCompile(`^[a-z_.]{1,60}$`)

// errorKind is the provider's code for an error ("rate_limit_error"), when it
// looks like one.
func errorKind(body []byte) string {
	var answer struct {
		Error struct {
			Type any `json:"type"`
			Code any `json:"code"`
		} `json:"error"`
	}
	_ = json.Unmarshal(body, &answer)
	for _, value := range []any{answer.Error.Code, answer.Error.Type} {
		if kind, _ := value.(string); kindFormat.MatchString(kind) {
			return kind
		}
	}
	return ""
}

func checkReply(text string, schema *Schema, fixCase bool) (data []byte, problem string) {
	var value any
	if json.Unmarshal([]byte(text), &value) != nil {
		return nil, "the reply isn't valid JSON"
	}
	if fixCase {
		value = schema.fixCase(value)
	}
	if problems := schema.Validate(value); problems != nil {
		return nil, strings.Join(problems[:min(len(problems), 10)], "; ")
	}
	data, err := marshal(value)
	if err != nil {
		return nil, "the reply can't be read back"
	}
	return data, ""
}

// record waits at most a few seconds, so a slow or failing database never
// costs the user an answer that is already there.
func (g *Gateway) record(ctx context.Context, u Usage) {
	limit := g.RecordTime
	if limit == 0 {
		limit = usageTime
	}
	ctx, cancel := context.WithTimeout(context.WithoutCancel(ctx), limit)
	defer cancel()
	if err := g.Record(ctx, u); err != nil {
		g.Log.ErrorContext(ctx, "ai: couldn't record the usage", "task", u.Function, "provider", u.Provider, "ok", u.OK)
	}
}

var taskName = regexp.MustCompile(`^[a-zA-Z0-9_-]{1,64}$`)

func checkTask(task Task) error {
	problems := task.Schema.Problems()
	if !taskName.MatchString(task.Name) {
		problems = append(problems, "the name must be 1 to 64 letters, digits, _ or -")
	}
	if task.MaxTokens < 0 {
		problems = append(problems, "MaxTokens can't be negative")
	}
	if problems != nil {
		return failure(Config, "task %s can't be sent: %s", task.Name, strings.Join(problems, "; "))
	}
	return nil
}

// checkInput refuses input no provider can take.
func checkInput(input []Part) (audio bool, err error) {
	if len(input) == 0 || len(input) == 1 && input[0].Image == nil && input[0].Audio == nil &&
		strings.TrimSpace(input[0].Text) == "" {
		return false, Bad("The input is empty")
	}
	images := 0
	for _, part := range input {
		switch {
		case part.Image != nil:
			images++
			switch part.Type {
			case "image/jpeg", "image/png", "image/webp", "image/gif":
			default:
				return false, Bad("Photos must be JPEG, PNG, WebP or GIF")
			}
			if len(part.Image) == 0 {
				return false, Bad("A photo is empty")
			}
		case part.Audio != nil:
			audio = true
			if len(part.Audio) == 0 || part.Type != "wav" && part.Type != "mp3" {
				return false, Bad("Audio must be WAV or MP3")
			}
		}
	}
	if images > maxImages {
		return false, Bad("At most %d photos per call", maxImages)
	}
	return audio, nil
}

// languageInstruction tells the model which language to write in (decision
// 0006). Without a word about accents, whole plans came back as "ceapa" and "branza".
func languageInstruction(locale string) (string, error) {
	tag, err := language.Parse(locale)
	if err != nil || len(locale) > 35 {
		return "", Bad("locale must be a language tag like \"ro\" or \"en-GB\"")
	}
	name := display.English.Tags().Name(tag)
	if name == "" || strings.HasPrefix(name, "Unknown") {
		name = tag.String()
	}
	return "Write every human-readable text value in " + name + " (" + tag.String() + "), with all the accents and special letters of that language. " +
		"Keep JSON keys and enum values exactly as the schema defines them.", nil
}
