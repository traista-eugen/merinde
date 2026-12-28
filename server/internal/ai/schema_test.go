package ai

import (
	"encoding/json"
	"reflect"
	"strings"
	"testing"
)

// The counterparts of schema_test.ts. Its cases for unknown keywords, open
// objects and optional properties have none: a Go Schema can't say them.

var recipe = Object(
	Prop("title", String(1, 80)),
	Prop("cover", Integer(1, 6)),
	Prop("servings", Amount()),
	Prop("expires_on", Date().OrNull()),
	Prop("unit", Enum("g", "kg", "ml", "l", "piece")),
	Prop("ingredients", Array(Object(
		Prop("name", String(0, 0)),
		Prop("quantity", AnyOf(Amount(), Pattern("^to taste$"))),
	), 1, 0)),
)

func value(t *testing.T, text string) map[string]any {
	t.Helper()
	var v map[string]any
	if err := json.Unmarshal([]byte(text), &v); err != nil {
		t.Fatal(err)
	}
	return v
}

func good(t *testing.T) map[string]any {
	return value(t, `{"title":"Mămăligă","cover":2,"servings":2.5,"expires_on":"2026-11-04","unit":"g",
		"ingredients":[{"name":"mălai","quantity":250},{"name":"sare","quantity":"to taste"}]}`)
}

func TestAMatchingValueHasNoProblems(t *testing.T) {
	if p := recipe.Problems(); p != nil {
		t.Error(p)
	}
	v := good(t)
	if p := recipe.Validate(v); p != nil {
		t.Error(p)
	}
	v["expires_on"] = nil
	if p := recipe.Validate(v); p != nil {
		t.Error(p)
	}
}

func TestEachMismatchIsReportedWithItsPath(t *testing.T) {
	list := func(text string) any { return []any{any(value(t, text))} }
	for _, c := range []struct {
		field string
		value any
		want  string
	}{
		{"title", "", "$.title: needs at least 1 characters"},
		{"title", strings.Repeat("ă", 81), "$.title: allows at most 80"},
		{"cover", 7.0, "$.cover: must be at most 6"},
		{"cover", 2.5, "$.cover: expected integer, got number"},
		{"servings", "2", "$.servings: expected number, got string"},
		{"servings", -1.0, "$.servings: must be at least 0"},
		{"expires_on", "2026-02-30", "$.expires_on: must be a date"},
		{"expires_on", "2026-2-3", "$.expires_on: must be a date"},
		{"unit", "cup", "$.unit: must be one of"},
		{"unit", []any{}, "$.unit: must be one of"},
		{"ingredients", []any{}, "$.ingredients: needs at least 1 items"},
		{"ingredients", list(`{"name":"x","quantity":"lots"}`), "$.ingredients[0].quantity: matches none"},
		{"ingredients", list(`{"name":"x"}`), `$.ingredients[0]: missing "quantity"`},
		{"extra", true, `$: unexpected property "extra"`},
		{"__proto__", true, `$: unexpected property "__proto__"`},
	} {
		v := good(t)
		v[c.field] = c.value
		if got := strings.Join(recipe.Validate(v), "\n"); !strings.Contains(got, c.want) {
			t.Errorf("%s: got %q, want %q", c.field, got, c.want)
		}
	}
	for want, v := range map[string]any{"got array": []any{}, "got null": nil} {
		if got := strings.Join(recipe.Validate(v), "\n"); !strings.Contains(got, "$: expected object, "+want) {
			t.Errorf("got %q", got)
		}
	}
	if p := Array(Bool(), 0, 1).Validate([]any{true, false}); len(p) != 1 {
		t.Errorf("too many items: %v", p)
	}
}

func TestSchemaProblems(t *testing.T) {
	bad := Object(
		Prop("a", &Schema{}),
		Prop("c", &Schema{types: []string{"array"}}),
		Prop("f", Pattern("(")),
		Prop("f", Bool()),
	)
	got := strings.Join(bad.Problems(), "\n")
	for _, want := range []string{"$.a: needs a type", "$.c: arrays need items", "$.f: invalid pattern", `$: "f" is there twice`} {
		if !strings.Contains(got, want) {
			t.Errorf("%q isn't in %q", want, got)
		}
	}
	for _, root := range []*Schema{nil, Array(Bool(), 0, 0), AnyOf(Bool()), Object().OrNull()} {
		if got := strings.Join(root.Problems(), "\n"); !strings.Contains(got, "root") {
			t.Errorf("got %q", got)
		}
	}
	deep := String(0, 0)
	for range 10 {
		deep = Object(Prop("x", deep))
	}
	if got := strings.Join(deep.Problems(), "\n"); !strings.Contains(got, "nested deeper than 10") {
		t.Errorf("got %q", got)
	}
	if p := deep.properties[0].Schema.Problems(); p != nil {
		t.Error(p)
	}
}

func TestPropertiesKeepTheirOrder(t *testing.T) {
	raw, err := json.Marshal(Object(Prop("z", Bool()), Prop("a", Enum("x", "y").OrNull().Describe("Pick <one>"))))
	if err != nil {
		t.Fatal(err)
	}
	want := `{"type":"object","properties":{"z":{"type":"boolean"},` +
		`"a":{"type":["string","null"],"description":"Pick \u003cone\u003e","enum":["x","y",null]}},` +
		`"required":["z","a"],"additionalProperties":false}`
	if string(raw) != want {
		t.Errorf("got  %s\nwant %s", raw, want)
	}
}

func TestEnumCaseIsPutRightAndNothingElse(t *testing.T) {
	shape := func(kind string) *Schema {
		return Object(Prop("kind", Enum(kind)), Prop("tags", Array(Enum("eggs"), 0, 0)), Prop("title", String(0, 0)))
	}
	schema := Array(AnyOf(shape("saved"), shape("new"), &Schema{types: []string{"null"}}), 0, 0)
	got := schema.fixCase([]any{value(t, `{"kind":"New","tags":["Eggs"],"title":"Eggs"}`), nil})
	want := []any{value(t, `{"kind":"new","tags":["eggs"],"title":"Eggs"}`), nil}
	if !reflect.DeepEqual(got, any(want)) || schema.Validate(got) != nil {
		t.Errorf("got %v", got)
	}
	// Wrong in another way: left as it was.
	wrong := []any{value(t, `{"kind":"New","tags":["Fish"],"title":"x"}`)}
	if got := schema.fixCase(wrong); !reflect.DeepEqual(got, any(wrong)) {
		t.Errorf("got %v", got)
	}
}

func TestAnthropicSchema(t *testing.T) {
	raw, err := json.Marshal(anthropicSchema(Object(
		Prop("dish", String(0, 0)),
		Prop("portions", Integer(1, 12)),
		Prop("course", Enum("soup", "main").OrNull()),
		Prop("days", Array(Bool(), 2, 7).Describe("Which days.")),
		Prop("one", Array(Bool(), 1, 0)),
	)))
	if err != nil {
		t.Fatal(err)
	}
	want := `{"type":"object","properties":{"dish":{"type":"string"},` +
		`"portions":{"type":"integer","description":"Must be at least 1 and at most 12."},` +
		`"course":{"anyOf":[{"type":"string","enum":["soup","main"]},{"type":"null"}]},` +
		`"days":{"type":"array","description":"Which days. Must be at least 2 items and at most 7 items.","items":{"type":"boolean"}},` +
		`"one":{"type":"array","items":{"type":"boolean"},"minItems":1}},` +
		`"required":["dish","portions","course","days","one"],"additionalProperties":false}`
	if string(raw) != want {
		t.Errorf("got  %s\nwant %s", raw, want)
	}
}
