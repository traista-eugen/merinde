// Command fakeai stands in for the AI providers while developing: it answers every request with the smallest
// value that fits the schema. Point MERINDE_FAKE_AI_URL at it. It isn't in the image.
//
// A key with "refused", "noaccess" or "nocredit" in it gets that answer.
package main

import (
	"encoding/json"
	"flag"
	"log"
	"net/http"
	"strings"
	"time"
)

type schema struct {
	Type       any               `json:"type"`
	Enum       []any             `json:"enum"`
	AnyOf      []schema          `json:"anyOf"`
	Properties map[string]schema `json:"properties"`
	Items      *schema           `json:"items"`
	MinItems   int               `json:"minItems"`
	MinLength  int               `json:"minLength"`
	Minimum    float64           `json:"minimum"`
	Format     string            `json:"format"`
}

func smallest(s schema) any {
	switch {
	case s.Enum != nil:
		return s.Enum[0]
	case s.AnyOf != nil:
		return smallest(s.AnyOf[len(s.AnyOf)-1]) // a new recipe rather than a saved one, which may not exist
	}
	kind, _ := s.Type.(string)
	if _, ok := s.Type.([]any); ok { // or null, which always fits
		return nil
	}
	switch kind {
	case "object":
		value := map[string]any{}
		for name, child := range s.Properties {
			value[name] = smallest(child)
		}
		return value
	case "array":
		list := []any{}
		for range s.MinItems {
			list = append(list, smallest(*s.Items))
		}
		return list
	case "string":
		if s.Format == "date" {
			return time.Now().UTC().Format(time.DateOnly)
		}
		return strings.Repeat("x", max(1, s.MinLength))
	case "integer", "number":
		return max(1, s.Minimum)
	case "boolean":
		return true
	}
	return nil
}

func answer(w http.ResponseWriter, r *http.Request) {
	key := r.Header.Get("x-api-key") + r.Header.Get("Authorization")
	for word, status := range map[string]int{"refused": 401, "noaccess": 403, "nocredit": 402} {
		if strings.Contains(key, word) {
			w.WriteHeader(status)
			return
		}
	}
	var body struct {
		OutputConfig struct {
			Format struct{ Schema schema } `json:"format"`
		} `json:"output_config"`
		ResponseFormat struct {
			JSONSchema struct{ Schema schema } `json:"json_schema"`
		} `json:"response_format"`
	}
	if err := json.NewDecoder(r.Body).Decode(&body); err != nil {
		http.Error(w, "not JSON", http.StatusBadRequest)
		return
	}
	w.Header().Set("Content-Type", "application/json")
	if r.Header.Get("x-api-key") != "" {
		text, _ := json.Marshal(smallest(body.OutputConfig.Format.Schema))
		json.NewEncoder(w).Encode(map[string]any{
			"content": []any{map[string]any{"type": "text", "text": string(text)}}, "stop_reason": "end_turn",
			"usage": map[string]int{"input_tokens": 50, "output_tokens": 10},
		})
		return
	}
	text, _ := json.Marshal(smallest(body.ResponseFormat.JSONSchema.Schema))
	json.NewEncoder(w).Encode(map[string]any{
		"choices": []any{map[string]any{"message": map[string]any{"content": string(text)}, "finish_reason": "stop"}},
		"usage":   map[string]int{"prompt_tokens": 50, "completion_tokens": 10},
	})
}

func main() {
	address := flag.String("listen", "127.0.0.1:8099", "where to listen")
	wait := flag.Duration("wait", 400*time.Millisecond, "how long an answer takes")
	flag.Parse()
	log.Printf("made-up AI providers on http://%s", *address)
	log.Fatal(http.ListenAndServe(*address, http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		time.Sleep(*wait)
		answer(w, r)
	})))
}
