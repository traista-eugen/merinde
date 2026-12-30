package allergy

import "testing"

func TestServings(t *testing.T) {
	for _, c := range []struct {
		portions []float64
		want     int
	}{
		{nil, 1}, {[]float64{0}, 1}, {[]float64{0.5}, 1}, {[]float64{0, 0, 0}, 3},
		{[]float64{1.5, 1, 0.75}, 4}, {[]float64{1.25, 0.75}, 2}, {[]float64{1.25, 1}, 3}, {[]float64{2, 2, 2, 2, 2, 2, 2, 2, 2, 2, 2}, 20},
	} {
		people := make([]Eater, len(c.portions))
		for i, size := range c.portions {
			people[i].Portion = size
		}
		if got := Servings(people); got != c.want {
			t.Errorf("%v: %d, want %d", c.portions, got, c.want)
		}
	}
}
