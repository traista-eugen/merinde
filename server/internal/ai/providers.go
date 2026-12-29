package ai

import (
	"encoding/base64"
	"encoding/json"
	"strconv"
	"strings"
)

// One adapter per provider: it turns the gateway's request into the
// provider's own, and its answer into a reply. Plain HTTP for all four, so
// they share one time limit, one error path and one fake in the tests.

const (
	metaURL      = "https://api.meta.ai/v1/chat/completions"
	openAIURL    = "https://api.openai.com/v1/chat/completions"
	anthropicURL = "https://api.anthropic.com/v1/messages"
	// Google's OpenAI-compatible address.
	geminiURL = "https://generativelanguage.googleapis.com/v1beta/openai/chat/completions"

	anthropicVersion = "2026-10-21"
	// Anthropic needs a cap on every request; the others have a default.
	anthropicMaxTokens = 16_000
	// Gemini refuses larger photos.
	geminiMaxImage = 10 << 20
)

// request is one call, in no provider's terms. The input is already checked.
type request struct {
	name      string
	model     string
	system    string
	input     []Part
	schema    *Schema
	effort    Effort
	maxTokens int
}

// reply is what a provider answered.
type reply struct {
	text string
	// problem is why there is no text to use; safe to log.
	problem string
	// refused: the model won't answer this input.
	refused bool
	// retry: asking the same model again might help.
	retry bool
	// Nil when the answer didn't say, so a gap in the counts stays visible.
	promptTokens     *int
	completionTokens *int
}

type adapter struct {
	url   string
	auth  func(key string) map[string]string
	build func(r request) (any, error)
	read  func(body []byte) (reply, error)
	// fixCase: the model may change the case of an enum value.
	fixCase bool
}

var adapters = map[Provider]adapter{
	Meta: {url: metaURL, auth: bearer, read: readChat, build: func(r request) (any, error) {
		body := chatBody(r)
		body.MaxTokens = r.maxTokens
		return body, nil
	}},
	OpenAI: {url: openAIURL, auth: bearer, read: readChat, build: func(r request) (any, error) {
		if r.effort == Minimal {
			r.effort = Low // GPT-6 has no "minimal"
		}
		body := chatBody(r)
		body.MaxCompletionTokens = r.maxTokens
		body.Store = new(bool) // don't keep the conversation in the account
		return body, nil
	}},
	Gemini: {url: geminiURL, auth: bearer, read: readChat, build: func(r request) (any, error) {
		for _, part := range r.input {
			if len(part.Image) > geminiMaxImage {
				return nil, Bad("A photo is over 10 MB")
			}
		}
		if r.effort == XHigh || r.effort == Max {
			r.effort = High // where Flash-Lite stops
		}
		body := chatBody(r)
		body.MaxTokens = r.maxTokens
		return body, nil
	}},
	Anthropic: {
		url: anthropicURL,
		auth: func(key string) map[string]string {
			return map[string]string{"x-api-key": key, "anthropic-version": anthropicVersion}
		},
		build: buildAnthropic, read: readAnthropic, fixCase: true,
	},
}

func bearer(key string) map[string]string { return map[string]string{"Authorization": "Bearer " + key} }

// The same budget would most likely be cut off again.
const cutOff = "the reply was cut off at max_tokens; raise the task's maximum"

// --- Meta, OpenAI and Gemini: chat completions, with small differences ---

type chatRequest struct {
	Model               string        `json:"model"`
	Messages            []chatMessage `json:"messages"`
	ResponseFormat      any           `json:"response_format"`
	Store               *bool         `json:"store,omitempty"`
	ReasoningEffort     Effort        `json:"reasoning_effort,omitempty"`
	MaxTokens           int           `json:"max_tokens,omitempty"`
	MaxCompletionTokens int           `json:"max_completion_tokens,omitempty"`
}

type chatMessage struct {
	Role    string `json:"role"`
	Content any    `json:"content"`
}

type object = map[string]any

func chatBody(r request) chatRequest {
	return chatRequest{
		Model:    r.model,
		Messages: []chatMessage{{"system", r.system}, {"user", content(r.input, chatPart)}},
		ResponseFormat: object{"type": "json_schema", "json_schema": object{
			"name": r.name, "schema": r.schema, "strict": true,
		}},
		ReasoningEffort: r.effort,
	}
}

// content is a plain text, or a list when the input has more than text.
func content(input []Part, convert func(Part) any) any {
	if len(input) == 1 && input[0].Image == nil && input[0].Audio == nil {
		return input[0].Text
	}
	parts := make([]any, len(input))
	for i, part := range input {
		parts[i] = convert(part)
	}
	return parts
}

func chatPart(p Part) any {
	switch {
	case p.Image != nil:
		url := "data:" + p.Type + ";base64," + base64.StdEncoding.EncodeToString(p.Image)
		return object{"type": "image_url", "image_url": object{"url": url}}
	case p.Audio != nil:
		return object{"type": "input_audio", "input_audio": object{
			"data": base64.StdEncoding.EncodeToString(p.Audio), "format": p.Type,
		}}
	}
	return object{"type": "text", "text": p.Text}
}

func readChat(body []byte) (reply, error) {
	var answer struct {
		Choices []struct {
			Message struct {
				Content any `json:"content"`
				Refusal any `json:"refusal"`
			} `json:"message"`
			FinishReason string `json:"finish_reason"`
		} `json:"choices"`
		Usage struct {
			PromptTokens     count `json:"prompt_tokens"`
			CompletionTokens count `json:"completion_tokens"`
		} `json:"usage"`
	}
	if err := json.Unmarshal(body, &answer); err != nil {
		return reply{}, err
	}
	var out reply
	if len(answer.Choices) == 0 {
		out = textReply(nil)
	} else if choice := answer.Choices[0]; choice.FinishReason == "length" {
		out = reply{problem: cutOff}
	} else if refusal, _ := choice.Message.Refusal.(string); refusal != "" || choice.FinishReason == "content_filter" {
		out = reply{problem: "the model refused", refused: true, retry: true}
	} else {
		out = textReply(choice.Message.Content)
	}
	out.promptTokens, out.completionTokens = answer.Usage.PromptTokens.n, answer.Usage.CompletionTokens.n
	return out, nil
}

// --- Anthropic: the Messages API ---

func buildAnthropic(r request) (any, error) {
	for _, part := range r.input {
		if part.Audio != nil { // modelFor never sends audio here
			return nil, failure(Config, "Anthropic models don't take audio")
		}
	}
	if r.maxTokens == 0 {
		r.maxTokens = anthropicMaxTokens
	}
	output := object{"format": object{"type": "json_schema", "schema": anthropicSchema(r.schema)}}
	switch r.effort {
	case "":
	case Minimal:
		output["effort"] = Low
	default:
		output["effort"] = r.effort
	}
	return object{
		"model":      r.model,
		"max_tokens": r.maxTokens,
		"system":     r.system,
		"messages": []chatMessage{{"user", content(r.input, func(p Part) any {
			if p.Image == nil {
				return object{"type": "text", "text": p.Text}
			}
			return object{"type": "image", "source": object{
				"type": "base64", "media_type": p.Type, "data": base64.StdEncoding.EncodeToString(p.Image),
			}}
		})}},
		"output_config": output,
	}, nil
}

func readAnthropic(body []byte) (reply, error) {
	var answer struct {
		Content []struct {
			Type string `json:"type"`
			Text string `json:"text"`
		} `json:"content"`
		StopReason string `json:"stop_reason"`
		Usage      struct {
			Input         count `json:"input_tokens"`
			Output        count `json:"output_tokens"`
			CacheCreation count `json:"cache_creation_input_tokens"`
			CacheRead     count `json:"cache_read_input_tokens"`
		} `json:"usage"`
	}
	if err := json.Unmarshal(body, &answer); err != nil {
		return reply{}, err
	}
	var out reply
	switch answer.StopReason {
	case "max_tokens":
		out = reply{problem: cutOff}
	case "refusal":
		out = reply{problem: "the model refused", refused: true}
	case "schema_enforcement_failed":
		out = reply{problem: "the reply doesn't match the schema", retry: true}
	default:
		// An answer can start with thinking blocks, so pick the text by type.
		var text strings.Builder
		for _, block := range answer.Content {
			if block.Type == "text" {
				text.WriteString(block.Text)
			}
		}
		out = textReply(text.String())
	}
	if in := answer.Usage.Input.n; in != nil {
		total := *in
		for _, cached := range []*int{answer.Usage.CacheCreation.n, answer.Usage.CacheRead.n} {
			if cached != nil {
				total += *cached
			}
		}
		out.promptTokens = &total
	}
	out.completionTokens = answer.Usage.Output.n
	return out, nil
}

// anthropicSchema is the schema without what Anthropic answers with a 400:
// number limits, array limits other than a minimum of 1, and an enum with null
// (written as anyOf instead). A dropped limit is told in the description, and
// the gateway checks the answer against the full schema either way.
func anthropicSchema(s *Schema) *Schema {
	if s == nil {
		return nil
	}
	out := *s
	out.minimum, out.maximum, out.minItems, out.maxItems = nil, nil, nil, nil
	var limits []string
	number := func(f float64) string { return strconv.FormatFloat(f, 'f', -1, 64) }
	if s.minimum != nil {
		limits = append(limits, "at least "+number(*s.minimum))
	}
	if s.maximum != nil {
		limits = append(limits, "at most "+number(*s.maximum))
	}
	if s.minItems != nil {
		if *s.minItems <= 1 {
			out.minItems = s.minItems
		} else {
			limits = append(limits, "at least "+strconv.Itoa(*s.minItems)+" items")
		}
	}
	if s.maxItems != nil {
		limits = append(limits, "at most "+strconv.Itoa(*s.maxItems)+" items")
	}
	if limits != nil {
		out.description = strings.TrimSpace(out.description + " Must be " + strings.Join(limits, " and ") + ".")
	}

	out.properties = make([]Property, len(s.properties))
	for i, p := range s.properties {
		out.properties[i] = Property{p.Name, anthropicSchema(p.Schema)}
	}
	out.items = anthropicSchema(s.items)
	if s.anyOf != nil {
		// Only a description may sit next to anyOf; the options have the types.
		options := make([]*Schema, len(s.anyOf))
		for i, option := range s.anyOf {
			options[i] = anthropicSchema(option)
		}
		return &Schema{description: out.description, anyOf: options}
	}
	if n := len(s.enum); n > 1 && s.enum[n-1] == nil { // OrNull puts null last
		options := []*Schema{{types: s.types[:len(s.types)-1], enum: s.enum[:n-1]}, {types: []string{"null"}}}
		return &Schema{description: out.description, anyOf: options}
	}
	return &out
}

// --- Shared ---

// count is a number of tokens, or nil for anything else.
type count struct{ n *int }

func (c *count) UnmarshalJSON(raw []byte) error {
	var f float64
	if string(raw) != "null" && json.Unmarshal(raw, &f) == nil {
		n := int(f)
		c.n = &n
	}
	return nil
}

func textReply(content any) reply {
	if text, _ := content.(string); strings.TrimSpace(text) != "" {
		return reply{text: text}
	}
	return reply{problem: "the reply is empty", retry: true}
}
