// Package tasks has everything the app asks an AI model to do: the prompt, the
// shape of the answer, and what code checks and repairs before anyone uses it.
// Tasks don't read the database or the clock; the caller gives them all they
// need.
package tasks

import (
	"bytes"
	"encoding/json"
	"math"
	"regexp"
	"strings"
	"time"
	"unicode"
	"unicode/utf8"

	"github.com/traista-eugen/merinde/server/internal/ai"
)

// maxRequest is how long a cook's request may be, in characters.
const maxRequest = 500

// requestText checks a text the cook typed.
func requestText(text, name string) (string, error) {
	text = strings.TrimSpace(text)
	if text == "" {
		return "", ai.Bad("%s is required", name)
	}
	if utf8.RuneCountInString(text) > maxRequest {
		return "", ai.Long(maxRequest)
	}
	return text, nil
}

// checkToday: the caller passes the user's local date, so "today" matches the
// phone.
func checkToday(today string) error {
	if !ai.IsDate(today) {
		return ai.Bad("today must be a date like 2026-11-04")
	}
	return nil
}

// addDays moves a date by a number of days.
func addDays(date string, days int) string {
	day, err := time.Parse(time.DateOnly, date)
	if err != nil {
		return date
	}
	return day.AddDate(0, 0, days).Format(time.DateOnly)
}

func roundTo(value float64, digits int) float64 {
	factor := math.Pow10(digits)
	return math.Floor((value+0x1p-52)*factor+0.5) / factor
}

var spaces = regexp.MustCompile(`[\s\p{Z}\x{feff}]+`)

func tidySpaces(text string) string { return spaces.ReplaceAllString(text, " ") }

// tidy makes one space of every run of spaces and line breaks; the model
// sometimes pads or wraps text.
func tidy(text string) string {
	return strings.TrimFunc(tidySpaces(text), unicode.IsSpace)
}

// compact is a value as JSON for a prompt, with letters and signs as typed.
func compact(v any) string {
	var b bytes.Buffer
	enc := json.NewEncoder(&b)
	enc.SetEscapeHTML(false)
	if err := enc.Encode(v); err != nil {
		panic(err) // plain structs of texts and numbers
	}
	return strings.TrimSuffix(b.String(), "\n")
}

// photos checks how many there are; the gateway checks their type.
func photos(images []ai.Part, max int) error {
	if len(images) == 0 {
		return ai.Bad("At least one photo is needed")
	}
	if len(images) > max {
		return ai.Bad("At most %d photos for this scan", max)
	}
	for _, image := range images {
		if image.Image == nil {
			return ai.Bad("Only photos can be sent for this scan")
		}
	}
	return nil
}

// allTasks is every task, for the tests that hold for all of them.
var allTasks = []ai.Task{generateTask, editTask, variantTask, planTask, pantryTask, labelTask, receiptTask, timesTask(3), separateTask, nutritionTask(3)}
