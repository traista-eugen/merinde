// Package ai is the only code that talks to AI providers. A task (package
// tasks) gives it fixed instructions, an input and the shape of the answer; it
// picks the provider, checks the answer and records what the call cost
// (docs/ai-models.md, decisions 0003 and 0008).
package ai

import "fmt"

// Code says what went wrong, for the app and for the logs.
type Code string

const (
	BadRequest    Code = "bad_request"    // the caller's input can't be used
	TooLong       Code = "too_long"       // a text the user typed is too long
	Config        Code = "config"         // no provider with a key, or a task the gateway can't send
	ModelRefused  Code = "model_refused"  // a -contributor model (decision 0003)
	Upstream      Code = "upstream"       // the provider was unreachable or returned an HTTP error
	Timeout       Code = "timeout"        // no answer in time
	InvalidOutput Code = "invalid_output" // no answer that fits the task's schema
	Refused       Code = "refused"        // the model won't answer this input
)

// Error is every error of this package.
type Error struct {
	Code    Code
	Message string
	// Status is the provider's HTTP status, for Upstream.
	Status int
	// Details is what the provider said about the error. It may repeat what we
	// sent, so it is never logged or shown.
	Details string
	// Kind is the provider's own code for the error, safe to log.
	Kind string
}

func (e *Error) Error() string { return e.LogText() }

// LogText is safe to log: it never holds the input, an answer or a key.
func (e *Error) LogText() string {
	text := fmt.Sprintf("ai %s: %s", e.Code, e.Message)
	if e.Kind != "" {
		text += " (" + e.Kind + ")"
	}
	return text
}

func failure(code Code, format string, args ...any) *Error {
	return &Error{Code: code, Message: fmt.Sprintf(format, args...)}
}

// Bad makes the error for input that can't be used. The message reaches the
// app.
func Bad(format string, args ...any) *Error { return failure(BadRequest, format, args...) }

// Long makes the error for a text over its limit, in characters.
func Long(limit int) *Error {
	return failure(TooLong, "The text is too long: at most %d characters", limit)
}

// Invalid makes the error for an answer a task can't use.
func Invalid(format string, args ...any) *Error { return failure(InvalidOutput, format, args...) }
