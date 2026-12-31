package tasks

import (
	"regexp"
	"slices"
	"strconv"
	"strings"
	"time"

	"github.com/dlclark/regexp2/v2"
)

// Keeps personal data from a receipt out of what ReadReceipt returns (#16,
// decision 0005). The prompt already forbids it; this is the second line of
// defence. It works by the role of a line, not by scanning every line for
// keywords:
//
//   - A line the reading ties to a purchased item (it has a price) is a product
//     line. Its text is kept as printed. Brand words such as MEGA, XTRA, CLUB,
//     PLATA, PAN or VISA, own-brand names, barcodes and article numbers on it
//     are not personal data.
//   - nonItemReason guards that decision: a line the model labelled as an item
//     but that is really a card-terminal, loyalty, staff, customer or contact
//     line is dropped whole. Nothing of it is stored.
//   - Header and footer lines are never returned as text. The few free-text
//     fields that remain (shop chain and branch, discount label, product names)
//     go through scrubFreeText, a small strict scrubber.

// pattern is an expression that looks around its match ("not after a letter"),
// which Go's own regexp can't do. Letters and spaces mean what they do in
// JavaScript, where these patterns come from.
type pattern struct{ *regexp2.Regexp }

func look(expr string, options ...regexp2.CompileOption) pattern {
	re := regexp2.MustCompile(expr, append(options, regexp2.ECMAScript)...)
	// Such an expression can take very long on a text made for it. The texts
	// here are 200 characters at most, so this never happens to a receipt.
	re.MatchTimeout = time.Second
	return pattern{re}
}

// lookAny ignores case.
func lookAny(expr string) pattern { return look(expr, regexp2.IgnoreCase) }

// in says whether the expression is in a text. When it can't tell, it says
// yes: dropping a line is safer than keeping it.
func (p pattern) in(text string) bool {
	found, err := p.MatchString(text)
	return found || err != nil
}

// replace changes every match. When that fails, the whole text goes.
func (p pattern) replace(text string, change func(match string) string) string {
	out, err := p.ReplaceFunc(text, func(m regexp2.Match) string { return change(m.String()) }, -1, -1)
	if err != nil {
		return ""
	}
	return out
}

func (p pattern) cut(text string) string {
	return p.replace(text, func(string) string { return cut })
}

const (
	letter    = "a-zăâîșşțţ"
	staffWord = `(?:casier(?:a|ă|ul|ului|i[tțţ](?:a|ă|ei))?|cashier|operato(?:r|rul|are|area)|v[aâ]nz[aă]to(?:r|are)(?:ul|ea)?|lucr[aă]to(?:r|are)(?:\s+comercial[aă]?)?)`
)

func lines(expr string) pattern { return look(expr, regexp2.IgnoreCase|regexp2.Multiline) }

// Staff and customer labels: the rest of the line is a name.
var staff = []pattern{
	// "Casier: Ioana P.", "CASIERITEI ANA", "Operatoare: Ana", "Operator 12",
	// "Vânzătoare: Elena", "VANZ: ION", "LUCRATOR COMERCIAL: ANA", "OP: Maria".
	// The word opens the line, has a colon, or a name follows it, perhaps after
	// a number ("CASA 02 CASIER ANA POPESCU", "POS 2 OPERATOR 14 ION"). "JOC
	// OPERATOR 49,99" and "DETERGENT OP. 2L" are products.
	lines(`(?:^\s*` + staffWord + `(?![` + letter + `0-9])|(?<![` + letter + `0-9])` + staffWord +
		`(?:\s*:|[\s.\-]+(?:\d+\s+)?[` + letter + `]{2,})|^\s*(?:op|v[aâ]nz)\s*[:.]).*$`),
	// "Bon emis de Ioana Popescu", "Ati fost servit de Dan", "Servit: Dan",
	// "V-a servit: Ana", "Served by Ana". A bare "servit de" counts only at the
	// start of the line: "TORT SERVIT DE CASA 500G" is a product.
	lines(`\b(?:emis|eliberat|[iî]ntocmit|operat)\s+de(?![a-z]).*$|\ba[tț]i\s+fost\s+(?:de)?servi[tț][aăie]?(?![a-z]).*$|^\s*(?:de)?servi[tț][aăie]?\s*(?:de(?![a-z])|:).*$|\bv-?\s?a(?:[tțţ]i)?\s+servit(?![a-z]).*$|\b(?:served|issued)\s+by(?![a-z]).*$`),
	// "Posesor card: POPESCU ION", "Detinator card POPESCU ION".
	lines(`(?<![a-z])(?:posesor|de[tțţ]in[aă]tor)(?:ul)?(?:\s+(?:de\s+)?card(?:ul|ului)?)?(?![a-z]).*$`),
	lines(`\b(?:client|customer|nume|name|titular|cump[aă]r[aă]tor)\s*:.*$`),
	// "CIF CLIENT RO12345678", "C.U.I. CUMPARATOR: 123": who the bill is for.
	lines(`(?<![` + letter + `])(?:c\.?i\.?f|c\.?u\.?i|cod\s+fiscal)[\s.:]*(?:client|cump[aă]r[aă]tor)(?:ul|ului)?(?![` + letter + `]).*$`),
	// "FACTURA PENTRU ANA POP", "REZERVAT PENTRU ANA". "SOS PENTRU PASTE" is a product, and "LAPTE PENTRU ANA POP" can't
	// be told from one.
	lines(`^\s*(?:bon|factur[aă]|comand[aă]|rezerva(?:t|re)|livrare|pl[aă]tit)(?:\s+(?:fiscal[aă]?|emis[aă]?))*\s+pentru\s+[` + letter + `]{2,}.*$`),
	// "Client Popescu Ion", "Client fidel Popescu Ion": a line that opens with
	// the customer, no colon. "Client fidel -2,00" has no name.
	lines(`^\s*(?:client|customer|cump[aă]r[aă]tor)(?:ul)?\s+(?:fidel\s+)?(?!(?:fidel|card|nr|cod|id)(?![` + letter + `]))[` + letter + `]{2,}.*$`),
}

// servedBy: a shop's name or address has no "servit de" of its own, so there
// it counts anywhere.
var servedBy = lines(`\b(?:de)?servi[tț][aăie]?\s+de(?![a-z]).*$`)

type shape struct {
	kind string
	pattern
	// take is the leading part of a match that is personal, or "" for none.
	// Nil: all of it.
	take func(match string) string
}

func (s shape) taken(match string) string {
	if s.take == nil {
		return match
	}
	return s.take(match)
}

func when(is func(string) bool) func(string) string {
	return func(match string) string {
		if is(match) {
			return match
		}
		return ""
	}
}

var masked = regexp.MustCompile(`[^\d -]`)

// shapes are personal wherever they stand, in the order they are cut.
var shapes = []shape{
	{"email", look(`[\w.+-]+@[\w-]+(?:\.[\w-]+)+`), nil},
	// The shape alone also fits product text ("XL40 SPAL AUTO COLOR"), so the
	// IBAN check digits must be right.
	{"iban", look(`(?<![A-Za-z0-9])[A-Z]{2}\d{2}(?: ?[A-Z0-9]{4}){3,7}(?: ?[A-Z0-9]{1,4})?(?![A-Za-z0-9])`), ibanPrefix},
	// 4-4-4-4 groups: "4111 1111 1111 1111", "**** **** **** 1234". With a mask
	// it is a card; all digits must pass the card checksum, or a product line
	// such as "OUA M 10BUC 2026 1028 1200 5" would be taken for one.
	{"card", look(`(?<![\w*#•])(?:[0-9Xx*#•]{4}[ -]){2,3}[0-9Xx*#•]{1,4}(?![\w*#•])`), when(func(match string) bool {
		return masked.MatchString(match) || isCardNumber(match)
	})},
	// Amex 4-6-5, and a bare run of card length.
	{"card", look(`(?<!\d)(?:\d{4}[ -]\d{6}[ -]\d{5}|\d{15,19})(?!\d)`), when(isCardNumber)},
	// A mask of 2 or more characters and the digits it leaves: glued
	// ("************1111", "411111******1111", "**34", "xxxx5678", "...1234") or
	// the last four after a space ("**** 1234"). A single star, a mask before a
	// size or a 3-digit number is product text: "2 BUC * 250 G", "LAPTE 1L
	// *1234", "PIZZA ** 450".
	{"card", lookAny(`(?<![\w*#•.])(?:\d{4,6})?(?:[*•]{2,}|#{2,}|x{2,}|\.{2,})[*#•x]*(?:\d{2,4}|[ -]\d{4})(?![\w*#•]|[.,]\d|\s?(?:g|gr|kg|ml|l|cl|buc)(?![a-z]))`), nil},
	// A long mask with no digits left at all.
	{"card", look(`(?<![\w*#•])(?:[*#•]{6,}|X{8,})(?![\w*#•])`), nil},
	// A Romanian personal number (CNP): 13 digits with the right structure and
	// control digit that aren't a valid EAN-13 barcode.
	{"national_id", look(`(?<!\d)\d{13}(?!\d)`), when(isCNP)},
}

var (
	// On a product line a 10-digit article number looks like a phone number, so
	// there a phone needs its label or its country code. The label alone is a
	// product word ("HUSA TELEFON 6.1", "MOBIL 1 5W30"), so a phone-length
	// number, 9 or more digits, must follow it.
	labelledPhone = lookAny(`(?<![a-z])(?:tel(?:efon)?|mobil|fax)(?![a-z])[\s.:]*[+(]?\d(?:[ .\-\/()]{0,2}\d){8,}|(?<![\d+])(?:\+|00)40(?:[ .\-\/()]{0,2}\d){9}(?!\d)`)
	contactLine   = lookAny(`^\s*(?:e-?mail|www)(?![a-z])`)
)

// nonItemReason says why a line the model returned as an item is not one: it
// carries personal data in a shape of its own, or it is a staff, customer,
// contact, card-terminal, loyalty or summary line. "" for a product line.
// Brand words on a product line ("APA PLATA", "MEGA PACK") never count.
func nonItemReason(text string) string {
	split := strings.Split(text, "\n")
	for _, line := range split {
		words := lineWords(line)
		if isLoyaltyLine(words) {
			return "loyalty"
		}
		if isTerminalLine(words) {
			return "card"
		}
	}
	for _, p := range staff {
		if p.in(text) {
			return "staff"
		}
	}
	for _, s := range shapes {
		m, err := s.FindStringMatch(text)
		for ; m != nil; m, err = s.FindNextMatch(m) {
			if s.taken(m.String()) != "" {
				return s.kind
			}
		}
		if err != nil {
			return s.kind
		}
	}
	if labelledPhone.in(text) || contactLine.in(text) {
		return "phone"
	}
	if slices.ContainsFunc(split, func(line string) bool { return isSummaryLine(lineWords(line)) }) {
		return "summary"
	}
	return ""
}

const (
	amount = "amount\x01"
	unit   = `(?:g|gr|kg|ml|l|cl|buc|bucati|buc[aă][tț]i|pcs|lei|ron|eur|euro|%)`
)

var (
	// "1000ML", "0.75L", "6X330ML", "100LEI", "1000 G" once joined.
	size     = regexp.MustCompile(`(?i)^(?:\d+x)?\d+(?:[.,]\d+)?` + unit + `$`)
	unitWord = regexp.MustCompile(`(?i)^(?:` + unit + `|x)$`)

	moneyAmount = look(`[-+]?\d+[.,]\d{2}\s?(?:lei|ron|eur|euro|%)(?![a-z0-9])`)
	decimalSize = look(`\d+[.,]\d+(?=\s?[a-z%])`)
	bareAmount  = look(`[-+]?\d+[.,]\d{2}(?!\d)`)
	wordBreak   = regexp.MustCompile("[\\s\\p{Z}\ufeff.:;,/#()\\[\\]<>{}\"'`=*•|]+")
)

// lineWords is the line as lower-case words, split on spaces and punctuation,
// so digits glued to a label ("CARD NR.1234", "VISA/1234") stand alone.
// Amounts become one placeholder word, and sizes stay whole.
func lineWords(line string) []string {
	line = strings.ToLower(line)
	money := func(string) string { return " " + amount + " " }
	// "49,98 LEI" and "19,00%" are amounts, not sizes.
	line = moneyAmount.replace(line, money)
	line = decimalSize.replace(line, func(size string) string {
		return strings.NewReplacer(".", "_", ",", "_").Replace(size)
	})
	line = bareAmount.replace(line, money)
	return slices.DeleteFunc(wordBreak.Split(line, -1), func(word string) bool { return word == "" || word == "-" })
}

var (
	payWord = regexp.MustCompile(`^(?:card(?:ul|ului)?|visa|master|mastercard|mc|maestro|amex|american|express|debit|credit|pl[aă]t[aă]|payment|contactless|pay|pan|pluxee|edenred|sodexo)$`)
	// A line that opens with one of these and has a 4-digit number is about the
	// card, whatever follows. "MC" and "MASTER" also open brand names.
	payOpener = regexp.MustCompile(`^(?:card(?:ul|ului)?|visa|mastercard|amex|debit|credit)$`)
	payFiller = regexp.MustCompile(`^(?:nr|no|num[aă]r|tip|cu|de|bancar|electron|apple|google|samsung|garmin|pos|aprobat[aă]?|achitat[aă]?|pl[aă]tit[aă]?|tranzac[tț]i[ea]|cashback|tichete?|mas[aă]|suma|total|lei|ron|eur|bt|bcr|brd|ing|cec|raiffeisen|unicredit|revolut)$`)
	// Words of a total, payment, change or VAT line.
	summaryWord = regexp.MustCompile(`^(?:total|subtotal|numerar|cash|rest|tva|vat|bon|fiscal|din|care|[a-z]|\d+%)$`)
	textWord    = regexp.MustCompile(`^[a-zăâîșşțţ]{2,}$`)
	onlyDigits  = regexp.MustCompile(`^\d+$`)
	fourOrMore  = regexp.MustCompile(`^\d{4,}$`)
	four        = regexp.MustCompile(`^\d{4}$`)
)

func after(words []string, i int) string {
	if i+1 < len(words) {
		return words[i+1]
	}
	return ""
}

func anyWord(words []string, is func(i int, word string) bool) bool {
	for i, word := range words {
		if is(i, word) {
			return true
		}
	}
	return false
}

func everyWord(words []string, is func(word string) bool) bool {
	return !slices.ContainsFunc(words, func(w string) bool { return !is(w) })
}

// isTerminalLine: a card-terminal line with last digits and no mask: "PLATA
// CARD VISA 1234", "CARD NR.1234", "PAN: 1234", "1234 VISA". Either the line
// is made only of payment words, numbers and amounts, or it opens with a card
// word and has no product size on it. "SALAM VISA 1234", "PAN CARRE 500G 1234"
// and "APA PLATA DORNA 2L 1234" are neither.
func isTerminalLine(words []string) bool {
	digits := func(shape *regexp.Regexp) func(int, string) bool {
		return func(i int, word string) bool {
			return shape.MatchString(word) && !unitWord.MatchString(after(words, i))
		}
	}
	if !anyWord(words, digits(fourOrMore)) || !slices.ContainsFunc(words, payWord.MatchString) {
		return false
	}
	if everyWord(words, func(w string) bool {
		return payWord.MatchString(w) || payFiller.MatchString(w) || onlyDigits.MatchString(w) || w == amount
	}) {
		return true
	}
	opener := slices.IndexFunc(words, func(w string) bool { return !payFiller.MatchString(w) })
	hasSize := anyWord(words, func(i int, word string) bool {
		return size.MatchString(word) || onlyDigits.MatchString(word) && unitWord.MatchString(after(words, i))
	})
	// Last digits are four; a longer number after a product word is a barcode
	// ("CARD SIM ORANGE 5942321000012").
	return opener >= 0 && payOpener.MatchString(words[opener]) && anyWord(words, digits(four)) && !hasSize
}

// isSummaryLine: a total, subtotal, payment-method, change or VAT line with no
// digits of a card on it: "TOTAL 49,98", "NUMERAR 100,00", "TVA B 9% 1,23".
// Nothing personal, but not something that was bought.
func isSummaryLine(words []string) bool {
	known := func(w string) bool {
		return summaryWord.MatchString(w) || payWord.MatchString(w) || payFiller.MatchString(w)
	}
	return slices.ContainsFunc(words, func(w string) bool { return textWord.MatchString(w) && known(w) }) &&
		everyWord(words, func(w string) bool { return w == amount || known(w) })
}

var (
	// A size as lineWords leaves it: "1000ml", "2_2l", "100m", "6x330ml".
	wordSize      = regexp.MustCompile(`^(?:\d{1,3}x)?\d{1,5}(?:_\d+)?[a-z%]{1,8}(?:x\d+)?$`)
	shopWord      = regexp.MustCompile(`^(?:kaufland|lidl|mega|image|carrefour|auchan|profi|penny|cora|selgros|metro)$`)
	loyaltyLabel  = regexp.MustCompile(`^(?:card(?:ul|ului)?|client(?:ul|ului)?|customer|fidel[a-z]*|loial[a-z]*|loyal[a-z]*|membr[a-z]*|member|(?:my)?club[a-z]*|clubcard|connect|xtra|plus)$`)
	loyaltyFiller = regexp.MustCompile(`^(?:nr|no|num[aă]r|cod|id|de|al|a|cu|act|for|good|puncte|points)$`)
	idWord        = regexp.MustCompile(`^[a-z0-9\-_]*\d[a-z0-9\-_]*$`)
)

// isLoyaltyLine: a loyalty or customer line: "Card client: 9876 5432 1098",
// "KAUFLAND CARD XTRA 2700012345678", "Lidl Plus ID AB12CD34EF". It has a
// loyalty label, an ID, and nothing else but shop and label words. A product
// word anywhere ("CARREFOUR BIO OUA … 5941355000688") makes it a product line.
func isLoyaltyLine(words []string) bool {
	// "Carrefour Act for Good" is a programme with no label word in it.
	label := strings.Contains(strings.Join(words, " "), "act for good")
	digits, mixedID := 0, false
	for i, word := range words {
		if word == amount || shopWord.MatchString(word) || loyaltyFiller.MatchString(word) {
			continue
		}
		// A size is product text, never an ID: "XTRA 1000ML", "CLUB 330ML".
		if wordSize.MatchString(word) || onlyDigits.MatchString(word) && unitWord.MatchString(after(words, i)) {
			return false
		}
		switch {
		case loyaltyLabel.MatchString(word):
			label = true
		case idWord.MatchString(word):
			count := countDigits(word)
			digits += count
			if !onlyDigits.MatchString(word) && count >= 2 && len(word) >= 4 {
				mixedID = true
			}
		default:
			return false
		}
	}
	return label && (digits >= 6 || mixedID)
}

func countDigits(text string) int {
	n := 0
	for _, r := range text {
		if r >= '0' && r <= '9' {
			n++
		}
	}
	return n
}

// field is a free-text field of a receipt.
type field string

const (
	chainField  field = "chain"
	branchField field = "branch"
	labelField  field = "label"
	nameField   field = "name"
)

// strict fields hold no numbers of their own.
func (f field) strict() bool { return f == labelField || f == chainField }

// cut marks where something was removed, so the label it leaves behind ("tel",
// "nr.", "ID") goes too, and only there: "Ficat de cod" keeps its cod.
const cut = "\x02"

var (
	labelBeforeCut = lookAny(`(?<![a-z])(?:tel(?:efon)?|mobil|fax|e-?mail|nr|no|id|cod|num[aă]r)?[\s,;:.\-#\/(<'"]*` + cut + `[\s>)'"` + cut + `]*`)
	digitGroups    = look(`(?<![A-Za-z0-9])\+?\(?\d+(?:[ .\/\-()]{1,2}\d+)*(?![A-Za-z0-9])`)
	codes          = look(`(?<![A-Za-z0-9])[A-Za-z0-9]+(?:[\/\-][A-Za-z0-9]+)*(?![A-Za-z0-9])`)
	edges          = regexp.MustCompile(`^[\s,;:.\-#/]+|[\s,;:\-#/(<]+$`)
)

// scrubFreeText is for the free-text fields a receipt still returns. It
// removes names after a staff label, emails, IBANs, card numbers and masks,
// phone numbers in any grouping, and ID-like numbers and codes, whatever
// punctuation joins them. A branch keeps its street numbers and postcode. May
// return "".
func scrubFreeText(text string, f field) string {
	for _, p := range staff {
		text = p.cut(text)
	}
	if f == chainField || f == branchField {
		text = servedBy.cut(text)
	}
	for _, s := range shapes {
		text = s.replace(text, func(match string) string {
			if taken := s.taken(match); taken != "" {
				return cut + match[len(taken):]
			}
			return match
		})
	}
	// Digit groups joined by spaces, dots, slashes, hyphens or brackets.
	text = digitGroups.replace(text, func(match string) string { return scrubDigitGroups(match, f) })
	// Letter-and-digit codes, also in parts: "AB12CD34EF", "AB12/CD34".
	text = codes.replace(text, func(match string) string {
		if isCode(match, f) {
			return cut
		}
		return match
	})
	if !strings.Contains(text, cut) {
		return tidy(text)
	}
	text = tidySpaces(labelBeforeCut.replace(text, func(string) string { return " " }))
	return edges.ReplaceAllString(text, "")
}

var dateLike = regexp.MustCompile(`^\d{1,4}[./\-]\d{1,2}[./\-]\d{1,4}$`)

func scrubDigitGroups(match string, f field) string {
	if dateLike.MatchString(match) {
		return match
	}
	total := countDigits(match)
	// Unbroken or punctuation-joined: an ID from 6 digits; a postcode has 6.
	longRun := 6
	if f == branchField {
		longRun = 7
	}
	if !strings.Contains(match, " ") {
		if total >= longRun {
			return cut
		}
		return match
	}
	phone := strings.HasPrefix(match, "+") || strings.HasPrefix(strings.TrimPrefix(match, "("), "0")
	parts := strings.Split(match, " ")
	// A label or a chain holds no numbers. A branch has a street number and a
	// postcode ("Str. Fabricii 12 400632"), a name a year and a size ("Vin 2021
	// 750 ml").
	grouped := len(parts) >= 3 && total >= 9
	if f.strict() {
		grouped = total >= 6
	}
	if phone && total >= 9 && total <= 13 || grouped {
		return cut
	}
	for i, part := range parts {
		if countDigits(part) >= longRun {
			parts[i] = cut
		}
	}
	return strings.Join(parts, " ")
}

// "100TABS", "16ROLE", "125GX4", "6X330ML", "11-16KG": sizes, not codes.
var sizeLike = regexp.MustCompile(`(?i)^(?:\d+x)?\d+(?:[.,\-]\d+)?[a-z%]+(?:x\d+)?$`)

func isCode(token string, f field) bool {
	if sizeLike.MatchString(token) {
		return false
	}
	compact := strings.NewReplacer("/", "", "-", "").Replace(token)
	digits := countDigits(compact)
	if digits == len(compact) || digits == 0 {
		return false
	}
	// An address and a product name have short codes of their own: "Bl.A12",
	// "DN1-km12", "CR2032", "COVID-19", "Omega-3-6-9".
	if f.strict() {
		return len(compact) >= 6 && digits >= 2
	}
	return len(compact) >= 8 && digits >= 4
}

// isCardNumber: 15 to 19 digits that pass the Luhn checksum of payment cards.
func isCardNumber(text string) bool {
	digits := digitsOf(text)
	if len(digits) < 15 || len(digits) > 19 {
		return false
	}
	sum := 0
	for i := range digits {
		d := digits[len(digits)-1-i]
		if i%2 == 1 {
			if d *= 2; d > 9 {
				d -= 9
			}
		}
		sum += d
	}
	return sum%10 == 0
}

func digitsOf(text string) []int {
	var digits []int
	for _, r := range text {
		if r >= '0' && r <= '9' {
			digits = append(digits, int(r-'0'))
		}
	}
	return digits
}

// ibanPrefix is the longest leading part of a match that is a valid IBAN (mod
// 97), or "". The pattern can run on into a capital word ("…0000 OK").
func ibanPrefix(match string) string {
	for end := len(match); end >= 15; end-- {
		if end < len(match) && match[end] != ' ' {
			continue
		}
		if isIBAN(match[:end]) {
			return match[:end]
		}
	}
	return ""
}

func isIBAN(text string) bool {
	iban := strings.ReplaceAll(text, " ", "")
	if len(iban) < 15 || len(iban) > 34 {
		return false
	}
	remainder := 0
	for _, r := range iban[4:] + iban[:4] {
		value := string(r)
		if r >= 'A' {
			value = strconv.Itoa(int(r) - 55)
		}
		for _, d := range value {
			remainder = (remainder*10 + int(d-'0')) % 97
		}
	}
	return remainder == 1
}

var (
	cnpKey   = []int{2, 7, 9, 1, 4, 6, 3, 5, 8, 2, 7, 9}
	cnpShape = regexp.MustCompile(`^[1-8]\d{2}(?:0[1-9]|1[0-2])(?:0[1-9]|[12]\d|3[01])(?:0[1-9]|[1-3]\d|4[0-6]|5[12])\d{4}$`)
)

func isCNP(text string) bool {
	if !cnpShape.MatchString(text) || isEAN13(text) {
		return false
	}
	digits, sum := digitsOf(text), 0
	for i, k := range cnpKey {
		sum += k * digits[i]
	}
	if sum %= 11; sum == 10 {
		sum = 1
	}
	return sum == digits[12]
}

func isEAN13(text string) bool {
	digits, sum := digitsOf(text), 0
	for i, d := range digits[:12] {
		sum += d * (1 + 2*(i%2))
	}
	return (10-sum%10)%10 == digits[12]
}
