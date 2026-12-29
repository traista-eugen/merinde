package allergy

import (
	"strings"
	"unicode"
)

// emojis are the ones that can stand for an allergy. The word is read as if it was typed. Of those that aren't sure
// the cook is told to look as well.
var emojis = map[rune]struct {
	word string
	sure bool
}{
	'🥜': {"alune", true}, // peanuts or any nuts
	'🥚': {"egg", true},
	'🥛': {"milk", true},
	'🐟': {"fish", true}, '🐠': {"fish", true},
	'🦐': {"shrimp", true}, '🦞': {"lobster", true}, '🦀': {"crab", true},
	'🦪': {"oyster", true}, '🦑': {"squid", true}, '🐙': {"octopus", true},

	'🌰': {"nuts", false}, '🍤': {"shrimp", false}, '🐚': {"scoica", false}, '🐌': {"snail", false},
	'🍣': {"sushi", false}, '🎣': {"fish", false}, '🐡': {"fish", false},
	'🍳': {"egg", false}, '🪺': {"egg", false},
	'🧀': {"cheese", false}, '🧈': {"butter", false}, '🍼': {"milk", false}, '🐄': {"milk", false}, '🐮': {"milk", false},
	'🍦': {"gelato", false}, '🍨': {"gelato", false}, '🍫': {"chocolate", false},
	'🌾': {"wheat", false}, '🍞': {"bread", false}, '🥖': {"baguette", false}, '🥐': {"croissant", false},
	'🥨': {"pretzel", false}, '🥯': {"bagel", false}, '🍝': {"spaghetti", false}, '🍕': {"pizza", false},
	'🥞': {"pancake", false}, '🧇': {"waffle", false}, '🍪': {"cookie", false}, '🍰': {"cake", false}, '🎂': {"cake", false},
	'🍺': {"beer", false}, '🍻': {"beer", false},
	'🍷': {"wine", false}, '🍾': {"champagne", false}, '🥂': {"champagne", false},
}

// bullets start a line and mean nothing.
const bullets = "●○◦■□▪▫◆◇▶►★☆✓✔☐☑°©®™"

type picture struct {
	text  string
	emoji bool
}

// pictures cuts a text at its emoji. Those that aren't known stay together in one piece.
func pictures(text string) []picture {
	var pieces []picture
	var now strings.Builder
	inEmoji := false // now holds unknown emoji
	end := func() {
		if now.Len() > 0 {
			pieces = append(pieces, picture{now.String(), inEmoji})
			now.Reset()
		}
	}
	for _, r := range text {
		_, known := emojis[r]
		switch {
		case known:
			end()
			pieces = append(pieces, picture{string(r), true})
			inEmoji = false
		case isEmoji(r):
			if !inEmoji {
				end()
				inEmoji = true
			}
			now.WriteRune(r)
		case unicode.Is(unicode.M, r) || unicode.Is(unicode.Cf, r) || unicode.Is(unicode.Sk, r): // belongs to what is before it
			if now.Len() > 0 {
				now.WriteRune(r)
			}
		default:
			if inEmoji {
				end()
				inEmoji = false
			}
			now.WriteRune(r)
		}
	}
	end()
	return pieces
}

// isEmoji: also one so new that this program doesn't know the character.
func isEmoji(r rune) bool {
	if strings.ContainsRune(bullets, r) {
		return false
	}
	return unicode.Is(unicode.So, r) ||
		!unicode.In(r, unicode.L, unicode.M, unicode.N, unicode.P, unicode.S, unicode.Z, unicode.Cc, unicode.Cf)
}

func emojiItem(text string) Item {
	for _, r := range text {
		if known, ok := emojis[r]; ok {
			item := newItem(known.word)
			item.Text = text
			item.Unchecked = item.Unchecked || !known.sure
			return item
		}
	}
	return Item{Text: text, Allergens: []Allergen{}, Terms: []string{}, Unchecked: true}
}

func invisible(r rune) bool {
	return unicode.IsSpace(r) || unicode.In(r, unicode.Z, unicode.Cc, unicode.Cf, unicode.M)
}
