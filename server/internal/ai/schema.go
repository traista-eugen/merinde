package ai

import (
	"bytes"
	"encoding/json"
	"fmt"
	"math"
	"regexp"
	"slices"
	"strconv"
	"strings"
	"time"
	"unicode/utf8"
)

// Schema is the part of JSON Schema a task may use. The same schema goes to
// the provider and is checked again here before an answer is used. Its form
// already keeps to the providers' strict modes: every object is closed and has
// all its properties; an optional field is a nullable one.
type Schema struct {
	types       []string
	description string
	properties  []Property
	items       *Schema
	minItems    *int
	maxItems    *int
	enum        []any
	anyOf       []*Schema
	minimum     *float64
	maximum     *float64
	minLength   int
	maxLength   int
	pattern     string
	date        bool
}

// Property is a field of an object. Models write fields in this order.
type Property struct {
	Name   string
	Schema *Schema
}

// Prop makes a property.
func Prop(name string, s *Schema) Property { return Property{name, s} }

// Object has exactly these properties.
func Object(properties ...Property) *Schema {
	return &Schema{types: []string{"object"}, properties: properties}
}

// Array holds from min to max items; a max of 0 means no limit.
func Array(items *Schema, min, max int) *Schema {
	s := &Schema{types: []string{"array"}, items: items}
	if min > 0 {
		s.minItems = &min
	}
	if max > 0 {
		s.maxItems = &max
	}
	return s
}

// String is a text of min to max characters; a max of 0 means no limit.
func String(min, max int) *Schema {
	return &Schema{types: []string{"string"}, minLength: min, maxLength: max}
}

// Pattern is a text that matches a regular expression.
func Pattern(pattern string) *Schema { return &Schema{types: []string{"string"}, pattern: pattern} }

// Date is a day like 2026-11-04.
func Date() *Schema { return &Schema{types: []string{"string"}, date: true} }

// Enum is one of these texts.
func Enum[S ~string](values ...S) *Schema {
	s := &Schema{types: []string{"string"}}
	for _, v := range values {
		s.enum = append(s.enum, string(v))
	}
	return s
}

// Bool is true or false.
func Bool() *Schema { return &Schema{types: []string{"boolean"}} }

// Amount is a number from 0 up.
func Amount() *Schema {
	zero := 0.0
	return &Schema{types: []string{"number"}, minimum: &zero}
}

// Integer is a whole number from min to max.
func Integer(min, max float64) *Schema {
	return &Schema{types: []string{"integer"}, minimum: &min, maximum: &max}
}

// Whole is any whole number.
func Whole() *Schema { return &Schema{types: []string{"integer"}} }

// AnyOf is one of several shapes.
func AnyOf(options ...*Schema) *Schema { return &Schema{anyOf: options} }

// OrNull also allows null.
func (s *Schema) OrNull() *Schema {
	c := *s
	c.types = append(slices.Clone(s.types), "null")
	if s.enum != nil {
		c.enum = append(slices.Clone(s.enum), nil)
	}
	return &c
}

// Describe adds a note for the model.
func (s *Schema) Describe(text string) *Schema {
	c := *s
	c.description = text
	return &c
}

// MarshalJSON writes the schema as providers take it.
func (s *Schema) MarshalJSON() ([]byte, error) {
	var b bytes.Buffer
	b.WriteByte('{')
	add := func(key string, value any) error {
		raw, err := marshal(value)
		if err != nil {
			return err
		}
		if b.Len() > 1 {
			b.WriteByte(',')
		}
		fmt.Fprintf(&b, "%q:%s", key, raw)
		return nil
	}
	var fields []struct {
		key   string
		value any
	}
	field := func(ok bool, key string, value any) {
		if ok {
			fields = append(fields, struct {
				key   string
				value any
			}{key, value})
		}
	}
	if len(s.types) == 1 {
		field(true, "type", s.types[0])
	} else {
		field(len(s.types) > 1, "type", s.types)
	}
	field(s.description != "", "description", s.description)
	if s.isObject() {
		names := make([]string, len(s.properties))
		for i, p := range s.properties {
			names[i] = p.Name
		}
		field(true, "properties", ordered(s.properties))
		field(true, "required", names)
		field(true, "additionalProperties", false)
	}
	field(s.items != nil, "items", s.items)
	field(s.minItems != nil, "minItems", s.minItems)
	field(s.maxItems != nil, "maxItems", s.maxItems)
	field(s.enum != nil, "enum", s.enum)
	field(s.anyOf != nil, "anyOf", s.anyOf)
	field(s.minimum != nil, "minimum", s.minimum)
	field(s.maximum != nil, "maximum", s.maximum)
	field(s.minLength > 0, "minLength", s.minLength)
	field(s.maxLength > 0, "maxLength", s.maxLength)
	field(s.pattern != "", "pattern", s.pattern)
	field(s.date, "format", "date")
	for _, f := range fields {
		if err := add(f.key, f.value); err != nil {
			return nil, err
		}
	}
	b.WriteByte('}')
	return b.Bytes(), nil
}

// ordered writes properties as an object, in order.
type ordered []Property

func (o ordered) MarshalJSON() ([]byte, error) {
	var b bytes.Buffer
	b.WriteByte('{')
	for i, p := range o {
		raw, err := p.Schema.MarshalJSON()
		if err != nil {
			return nil, err
		}
		if i > 0 {
			b.WriteByte(',')
		}
		fmt.Fprintf(&b, "%q:%s", p.Name, raw)
	}
	b.WriteByte('}')
	return b.Bytes(), nil
}

// marshal is json.Marshal without turning <, > and & into escapes: prompts and
// stored recipes keep them as typed.
func marshal(v any) ([]byte, error) {
	var b bytes.Buffer
	enc := json.NewEncoder(&b)
	enc.SetEscapeHTML(false)
	if err := enc.Encode(v); err != nil {
		return nil, err
	}
	return bytes.TrimSuffix(b.Bytes(), []byte("\n")), nil
}

func (s *Schema) isObject() bool { return slices.Contains(s.types, "object") }

// maxDepth: Meta rejects schemas nested deeper than this.
const maxDepth = 10

// Problems lists what is wrong with a task's schema.
func (s *Schema) Problems() []string {
	var problems []string
	if s == nil || !slices.Equal(s.types, []string{"object"}) || s.anyOf != nil {
		return []string{"$: the root must be a plain object"}
	}
	s.walk("$", 1, &problems)
	return problems
}

func (s *Schema) walk(path string, depth int, problems *[]string) {
	report := func(format string, args ...any) {
		*problems = append(*problems, path+": "+fmt.Sprintf(format, args...))
	}
	if depth > maxDepth {
		report("nested deeper than %d levels", maxDepth)
		return
	}
	if s.types == nil && s.anyOf == nil {
		report("needs a type or anyOf")
	}
	if _, err := regexp.Compile(s.pattern); err != nil {
		report("invalid pattern")
	}
	names := map[string]bool{}
	for _, p := range s.properties {
		if names[p.Name] {
			report("%q is there twice", p.Name)
		}
		names[p.Name] = true
		p.Schema.walk(path+"."+p.Name, depth+1, problems)
	}
	if slices.Contains(s.types, "array") {
		if s.items == nil {
			report("arrays need items")
		} else {
			s.items.walk(path+"[]", depth+1, problems)
		}
	}
	for i, option := range s.anyOf {
		option.walk(fmt.Sprintf("%s.anyOf[%d]", path, i), depth, problems)
	}
}

// Validate checks a decoded JSON value; one message per problem. A message
// never holds a value, only where it is and what the schema wants.
func (s *Schema) Validate(value any) []string {
	var problems []string
	s.check(value, "$", &problems)
	return problems
}

func (s *Schema) check(value any, path string, problems *[]string) {
	report := func(format string, args ...any) {
		*problems = append(*problems, path+": "+fmt.Sprintf(format, args...))
	}
	if s.anyOf != nil && !slices.ContainsFunc(s.anyOf, func(o *Schema) bool { return len(o.Validate(value)) == 0 }) {
		report("matches none of the allowed shapes")
		return
	}
	if s.enum != nil && !inEnum(s.enum, value) {
		allowed, _ := marshal(s.enum)
		report("must be one of %s", allowed)
		return
	}
	actual := typeOf(value)
	if s.types != nil && !slices.Contains(s.types, actual) &&
		(actual != "integer" || !slices.Contains(s.types, "number")) {
		report("expected %s, got %s", strings.Join(s.types, " or "), actual)
		return
	}
	switch value := value.(type) {
	case string:
		length := utf8.RuneCountInString(value)
		if length < s.minLength {
			report("needs at least %d characters", s.minLength)
		}
		if s.maxLength > 0 && length > s.maxLength {
			report("allows at most %d characters", s.maxLength)
		}
		if s.pattern != "" && !regexp.MustCompile(s.pattern).MatchString(value) {
			report("doesn't match %s", s.pattern)
		}
		if s.date && !IsDate(value) {
			report("must be a date like 2026-11-04")
		}
	case float64:
		if s.minimum != nil && value < *s.minimum {
			report("must be at least %v", *s.minimum)
		}
		if s.maximum != nil && value > *s.maximum {
			report("must be at most %v", *s.maximum)
		}
	case []any:
		if s.minItems != nil && len(value) < *s.minItems {
			report("needs at least %d items", *s.minItems)
		}
		if s.maxItems != nil && len(value) > *s.maxItems {
			report("allows at most %d items", *s.maxItems)
		}
		if s.items != nil {
			for i, item := range value {
				s.items.check(item, path+"["+strconv.Itoa(i)+"]", problems)
			}
		}
	case map[string]any:
		if !s.isObject() {
			return // anyOf has checked it
		}
		known := map[string]bool{}
		for _, p := range s.properties {
			known[p.Name] = true
			if child, ok := value[p.Name]; ok {
				p.Schema.check(child, path+"."+p.Name, problems)
			} else {
				report("missing %q", p.Name)
			}
		}
		for name := range value {
			if !known[name] {
				report("unexpected property %q", name)
			}
		}
	}
}

func inEnum(enum []any, value any) bool {
	switch value.(type) {
	case string, nil:
		return slices.Contains(enum, value)
	}
	return false
}

func typeOf(value any) string {
	switch value := value.(type) {
	case nil:
		return "null"
	case []any:
		return "array"
	case float64:
		if value == math.Trunc(value) {
			return "integer"
		}
		return "number"
	case string:
		return "string"
	case bool:
		return "boolean"
	}
	return "object"
}

// IsDate says whether a text is a day that exists, like 2026-11-04.
func IsDate(text string) bool {
	_, err := time.Parse(time.DateOnly, text)
	return err == nil && len(text) == len(time.DateOnly)
}

// fixCase puts enum values back in the schema's spelling when only their case
// differs: Claude models up to 5.5 don't guarantee it. It changes nothing
// else, and returns a copy.
func (s *Schema) fixCase(value any) any {
	switch value := value.(type) {
	case string:
		allowed := slices.Clone(s.enum)
		for _, option := range s.anyOf {
			allowed = append(allowed, option.enum...)
		}
		if slices.Contains(allowed, any(value)) {
			return value
		}
		var same []string
		for _, option := range allowed {
			if text, ok := option.(string); ok && strings.EqualFold(text, value) {
				same = append(same, text)
			}
		}
		if len(same) == 1 {
			return same[0]
		}
		return value
	case nil, bool, float64:
		return value
	}
	if s.anyOf != nil {
		for _, option := range s.anyOf {
			if fixed := option.fixCase(value); len(option.Validate(fixed)) == 0 {
				return fixed
			}
		}
		return value
	}
	switch value := value.(type) {
	case []any:
		if s.items == nil {
			return value
		}
		fixed := make([]any, len(value))
		for i, item := range value {
			fixed[i] = s.items.fixCase(item)
		}
		return fixed
	case map[string]any:
		fixed := make(map[string]any, len(value))
		for name, child := range value {
			fixed[name] = child
		}
		for _, p := range s.properties {
			if child, ok := value[p.Name]; ok {
				fixed[p.Name] = p.Schema.fixCase(child)
			}
		}
		return fixed
	}
	return value
}
