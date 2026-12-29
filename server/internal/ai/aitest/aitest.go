// Package aitest has a made-up AI provider for tests. Nothing it gets leaves
// the computer.
package aitest

import (
	"bytes"
	"context"
	"encoding/json"
	"errors"
	"io"
	"log/slog"
	"net/http"
	"sync"

	"github.com/traista-eugen/merinde/server/internal/ai"
)

// Request is what a provider got.
type Request struct {
	URL    string
	Header http.Header
	// Raw is the body as sent, and Body the same, decoded.
	Raw  []byte
	Body map[string]any
}

// Reply answers one request. A provider that hangs waits for ctx.
type Reply func(ctx context.Context, r Request) (*http.Response, error)

// Fake answers each request with the next reply, or fails when there is none.
type Fake struct {
	mu       sync.Mutex
	replies  []Reply
	requests []Request
	rows     []ai.Usage
}

// New makes a fake with these replies.
func New(replies ...Reply) *Fake { return &Fake{replies: replies} }

// Add puts more replies behind the others.
func (f *Fake) Add(replies ...Reply) {
	f.mu.Lock()
	defer f.mu.Unlock()
	f.replies = append(f.replies, replies...)
}

// Forget drops the replies that weren't needed.
func (f *Fake) Forget() {
	f.mu.Lock()
	defer f.mu.Unlock()
	f.replies = nil
}

// Requests lists what was sent so far.
func (f *Fake) Requests() []Request {
	f.mu.Lock()
	defer f.mu.Unlock()
	return append([]Request(nil), f.requests...)
}

// Rows lists the usage records so far.
func (f *Fake) Rows() []ai.Usage {
	f.mu.Lock()
	defer f.mu.Unlock()
	return append([]ai.Usage(nil), f.rows...)
}

// RoundTrip makes Fake a transport.
func (f *Fake) RoundTrip(r *http.Request) (*http.Response, error) {
	defer r.Body.Close()
	raw, err := io.ReadAll(r.Body)
	if err != nil {
		return nil, err
	}
	got := Request{URL: r.URL.String(), Header: r.Header.Clone(), Raw: raw}
	if err := json.Unmarshal(raw, &got.Body); err != nil {
		return nil, err
	}
	f.mu.Lock()
	f.requests = append(f.requests, got)
	if len(f.replies) == 0 {
		f.mu.Unlock()
		return nil, errors.New("no reply left")
	}
	reply := f.replies[0]
	f.replies = f.replies[1:]
	f.mu.Unlock()
	return reply(r.Context(), got)
}

// Gateway asks this fake, with these providers.
func (f *Fake) Gateway(targets ...ai.Target) *ai.Gateway {
	return &ai.Gateway{
		Targets: func(context.Context, string) []ai.Target { return targets },
		Record: func(_ context.Context, u ai.Usage) error {
			f.mu.Lock()
			defer f.mu.Unlock()
			f.rows = append(f.rows, u)
			return nil
		},
		Log:       slog.New(slog.DiscardHandler),
		Transport: f,
	}
}

// Spark is Meta's model with a made-up key.
var Spark = ai.Target{Provider: ai.Meta, Model: "muse-spark-1.3", Key: "test-key"}

// Status answers with an HTTP status and a body.
func Status(status int, body string) Reply {
	return func(context.Context, Request) (*http.Response, error) {
		return &http.Response{
			StatusCode: status, Header: http.Header{"Content-Type": {"application/json"}},
			Body: io.NopCloser(bytes.NewBufferString(body)),
		}, nil
	}
}

// JSON answers 200 with a value.
func JSON(value any) Reply {
	raw, err := json.Marshal(value)
	if err != nil {
		panic(err)
	}
	return Status(http.StatusOK, string(raw))
}

// Chat is an answer as Meta, OpenAI and Gemini give it: 100 tokens in, 20 out.
func Chat(content string) Reply { return ChatEnding(content, "stop") }

// ChatEnding is Chat with a finish reason.
func ChatEnding(content, reason string) Reply {
	return JSON(map[string]any{
		"id": "chatcmpl-test", "object": "chat.completion",
		"choices": []any{map[string]any{
			"index": 0, "message": map[string]any{"role": "assistant", "content": content}, "finish_reason": reason,
		}},
		"usage": map[string]any{"prompt_tokens": 100, "completion_tokens": 20, "total_tokens": 120},
	})
}

// Message is an answer as Anthropic gives it, thinking first.
func Message(text string) Reply {
	return JSON(map[string]any{
		"id": "msg_test", "type": "message", "role": "assistant",
		"content": []any{
			map[string]any{"type": "thinking", "thinking": "", "signature": "c2ln"},
			map[string]any{"type": "text", "text": text},
		},
		"stop_reason": "end_turn",
		"usage":       map[string]any{"input_tokens": 100, "output_tokens": 20},
	})
}

// Hang never answers.
func Hang(ctx context.Context, _ Request) (*http.Response, error) {
	<-ctx.Done()
	return nil, ctx.Err()
}
