package tasks

import (
	"context"
	"math"
	"slices"

	"github.com/traista-eugen/merinde/server/internal/ai"
)

// Reading a receipt: a photo becomes the shop, date, total and product lines,
// each matched to a candidate product or proposed as a new one (#16, #41).
//
// A receipt carries card digits, loyalty numbers and names. The schema has no
// field for them and the prompt forbids them. As a second defence, only a line
// with a price is kept as a product, a card-terminal, loyalty, staff or
// contact line returned as one is dropped whole, and the few free-text fields
// are scrubbed (personal.go).

const (
	maxReceiptPhotos = 4
	maxCandidates    = 300
	maxReceiptLines  = 120
	maxCandidateName = 120
	// priceTolerance is for checking regular price - discount = paid.
	priceTolerance = 0.02
	// totalTolerance is for checking that the lines add up to the total.
	totalTolerance = 0.05
)

// Candidate is a product of the shared catalogue a line might be.
type Candidate struct {
	ID    string `json:"id"`
	Name  string `json:"name"`
	Brand string `json:"brand,omitempty"`
}

// ReadReceipt is what a receipt is read with.
type ReadReceipt struct {
	Locale    string
	Household string
	// Photos of one receipt, in reading order: JPEG, PNG or WebP.
	Photos []ai.Part
	// Candidates are products the lines may be matched to.
	Candidates []Candidate
	// Today is the user's local date, for two-digit years and sanity checks.
	Today string
}

// What a line of a receipt can be.
const (
	Item    = "item"
	Deposit = "deposit" // for a bottle or can (SGR)
	Return  = "return"  // money given back, also written as a positive amount
)

// ReceiptLine is one product bought, a deposit, or money given back.
type ReceiptLine struct {
	// Kind is Item, Deposit or Return.
	Kind string `json:"kind"`
	// RawText is as printed, never translated.
	RawText  string   `json:"raw_text"`
	Name     string   `json:"name"`
	Quantity *float64 `json:"quantity"`
	// Unit is spelled as in the database's measure_unit.
	Unit *string `json:"unit"`
	// UnitPrice is the price of one unit as printed.
	UnitPrice *float64 `json:"unit_price"`
	// RegularPrice is the line's price before discounts.
	RegularPrice *float64 `json:"regular_price"`
	// PaidPrice is what was paid, after discounts. Spending uses this.
	PaidPrice float64  `json:"paid_price"`
	Discount  *float64 `json:"discount"`
	// DiscountLabel is the programme as printed ("Lidl Plus"); never an ID.
	DiscountLabel     *string   `json:"discount_label"`
	LoyaltyCardNeeded bool      `json:"loyalty_card_needed"`
	PackSize          *PackSize `json:"pack_size"`
	// IsFood is false for bags, deposits and cleaning products.
	IsFood bool `json:"is_food"`
	// ProductID is one of the candidates' or nil.
	ProductID *string `json:"product_id"`
	// NewProductName is set exactly when ProductID is nil.
	NewProductName *string `json:"new_product_name"`
	// Uncertain lines are shown under "Check these".
	Uncertain bool `json:"uncertain"`
	// Doubtful: what was checked here doesn't fit, such as its amounts, whatever the model says about the match.
	Doubtful bool `json:"-"`
}

// PackSize is the size of a package.
type PackSize struct {
	Amount float64 `json:"amount"`
	Unit   string  `json:"unit"`
}

// Shop is where the receipt is from.
type Shop struct {
	Chain  *string `json:"chain"`
	Branch *string `json:"branch"`
	// Country is its ISO code, such as RO.
	Country *string `json:"country"`
}

// Receipt is what a receipt says.
type Receipt struct {
	// IsReceipt is false when the photo isn't one; the rest is then empty.
	IsReceipt bool    `json:"is_receipt"`
	Shop      Shop    `json:"shop"`
	Date      *string `json:"date"`
	Time      *string `json:"time"`     // HH:MM
	Currency  *string `json:"currency"` // ISO 4217
	// Total is the amount paid.
	Total *float64 `json:"total"`
	// TotalUncertain: the lines don't add up to Total, so one was probably
	// missed or read twice. Worked out here, not by the model.
	TotalUncertain bool          `json:"total_uncertain"`
	Lines          []ReceiptLine `json:"lines"`
}

var receiptTask = ai.Task{
	Name: "receipt-parse", Effort: ai.Medium, System: receiptSystem, Schema: receiptSchema(),
	// Thinking shares this, and an answer cut off at it fails the whole scan. A
	// line is about 150 tokens, so the most lines need about 18,000. A cap, not
	// a spend: short receipts cost the same.
	MaxTokens: 32_000,
}

func receiptSchema() *ai.Schema {
	units := []string{"pc", "g", "kg", "ml", "l"}
	money := func(about string) *ai.Schema { return ai.Amount().OrNull().Describe(about) }
	return ai.Object(
		ai.Prop("is_receipt", ai.Bool().Describe("False when the photos don't show a shop receipt.")),
		ai.Prop("shop", ai.Object(
			ai.Prop("chain", ai.String(0, 60).OrNull()),
			ai.Prop("branch", ai.String(0, 60).OrNull()),
			ai.Prop("country", ai.Pattern(`^[A-Z]{2}$`).OrNull().Describe("ISO 3166 code, e.g. RO.")),
		)),
		ai.Prop("date", ai.Date().OrNull()),
		ai.Prop("time", ai.Pattern(`^([01]\d|2[0-3]):[0-5]\d$`).OrNull().Describe("HH:MM, 24-hour.")),
		ai.Prop("currency", ai.Pattern(`^[A-Z]{3}$`).OrNull().Describe("ISO 4217 code, e.g. RON.")),
		ai.Prop("total", money("The amount actually paid, after discounts.")),
		ai.Prop("lines", ai.Array(ai.Object(
			ai.Prop("kind", ai.Enum(Item, Deposit, Return)),
			ai.Prop("raw_text", ai.String(1, 200).Describe("The line exactly as printed. Never translated, expanded or corrected.")),
			ai.Prop("name", ai.String(1, 100).Describe("Plain product name, abbreviation expanded, no quantity.")),
			ai.Prop("quantity", money("How many were bought, or the weight.")),
			ai.Prop("unit", ai.Enum(units...).OrNull().Describe("The unit of quantity.")),
			ai.Prop("unit_price", money("Price of one unit as printed.")),
			ai.Prop("regular_price", money("The line's price before discounts.")),
			ai.Prop("paid_price", ai.Amount().Describe("Paid for the line, after its discounts.")),
			ai.Prop("discount", money("The positive amount taken off this line, or null.")),
			ai.Prop("discount_label", ai.String(0, 60).OrNull().Describe(
				`The programme or promotion as printed, e.g. "Lidl Plus". Never a number or ID.`)),
			ai.Prop("loyalty_card_needed", ai.Bool()),
			ai.Prop("pack_size", ai.Object(
				ai.Prop("amount", ai.Amount()),
				ai.Prop("unit", ai.Enum(units...)),
			).OrNull().Describe("Package size from the line text.")),
			ai.Prop("is_food", ai.Bool()),
			ai.Prop("product_id", ai.String(0, 64).OrNull().Describe("An id from the candidate list, or null.")),
			ai.Prop("new_product_name", ai.String(0, 100).OrNull().Describe("Set exactly when product_id is null.")),
			ai.Prop("uncertain", ai.Bool()),
		), 0, maxReceiptLines)),
	)
}

func (in ReadReceipt) prompt() (ai.Call, error) {
	if err := checkToday(in.Today); err != nil {
		return ai.Call{}, err
	}
	if err := photos(in.Photos, maxReceiptPhotos); err != nil {
		return ai.Call{}, err
	}
	if len(in.Candidates) > maxCandidates {
		return ai.Call{}, ai.Bad("At most %d candidate products per receipt", maxCandidates)
	}
	list := "There are no candidate products: set product_id to null on every line."
	if len(in.Candidates) > 0 {
		candidates := make([]Candidate, len(in.Candidates))
		for i, c := range in.Candidates {
			name := []rune(tidy(c.Name))
			if c.ID == "" || len(c.ID) > 64 || len(name) == 0 {
				return ai.Call{}, ai.Bad("Each candidate needs an id (up to 64 characters) and a name")
			}
			candidates[i] = Candidate{ID: c.ID, Name: string(name[:min(len(name), maxCandidateName)]), Brand: tidy(c.Brand)}
		}
		list = "Candidate products, as JSON (use only these ids):\n" + compact(candidates)
	}
	return ai.Call{
		Locale: in.Locale, Household: in.Household,
		Input: append(ai.Text("Today is "+in.Today+".\n\n"+list), in.Photos...),
	}, nil
}

// Run reads the receipt.
func (in ReadReceipt) Run(ctx context.Context, g *ai.Gateway) (Receipt, error) {
	call, err := in.prompt()
	if err != nil {
		return Receipt{}, err
	}
	result, err := ai.Run[Receipt](ctx, g, receiptTask, call)
	if err != nil {
		return Receipt{}, err
	}
	ids := make([]string, len(in.Candidates))
	for i, c := range in.Candidates {
		ids[i] = c.ID
	}
	out := cleanReceipt(result.Data, in.Today, ids)
	if len(in.Photos) > 1 && (out.Total == nil || out.TotalUncertain) {
		doubtRepeats(out.Lines)
	}
	return out, nil
}

// doubtRepeats marks lines that come twice in a row, alone or as a group: photos overlap, and what is at the end of one
// is at the start of the next. Only somebody with the paper can tell that from two of the same.
func doubtRepeats(lines []ReceiptLine) {
	same := func(a, b ReceiptLine) bool {
		return a.RawText == b.RawText && a.PaidPrice == b.PaidPrice && a.Kind == b.Kind
	}
	for long := 1; long <= len(lines)/2; long++ {
		for at := 0; at+2*long <= len(lines); at++ {
			if slices.EqualFunc(lines[at:at+long], lines[at+long:at+2*long], same) {
				for i := range long {
					lines[at+long+i].Uncertain, lines[at+long+i].Doubtful = true, true
				}
			}
		}
	}
}

// cleanReceipt makes the model's receipt safe and consistent before it leaves
// this package:
//   - a line is a product only if it has a price; one without, or one that is
//     really a card, loyalty, staff or contact line, is dropped whole. A
//     product line keeps its text as printed;
//   - personal data is removed from the shop, discount labels and names;
//   - a product id the model made up is replaced by a proposed new product;
//   - money is rounded to cents, a purchase date in the future is dropped;
//   - a discount that is missing is worked out from the two prices;
//   - a line whose prices or amounts don't add up or whose quantity is 0 is uncertain;
//   - TotalUncertain is set when the lines don't add up to the total.
func cleanReceipt(r Receipt, today string, candidates []string) Receipt {
	if !r.IsReceipt {
		return Receipt{Lines: []ReceiptLine{}}
	}
	out := Receipt{
		IsReceipt: true, Time: r.Time, Currency: r.Currency, Total: rounded(r.Total), Lines: []ReceiptLine{},
		Shop: Shop{Chain: cleanText(r.Shop.Chain, chainField), Branch: cleanText(r.Shop.Branch, branchField), Country: r.Shop.Country},
	}
	paid := 0.0
	for _, line := range r.Lines {
		if clean, ok := cleanLine(line, candidates); ok {
			clean.Uncertain = clean.Uncertain || clean.Doubtful
			out.Lines = append(out.Lines, clean)
			if clean.Kind == Return {
				paid -= clean.PaidPrice
			} else {
				paid += clean.PaidPrice
			}
		}
	}
	if r.Date != nil && ai.IsDate(*r.Date) && *r.Date <= today {
		out.Date = r.Date
	}
	out.TotalUncertain = out.Total != nil && len(out.Lines) > 0 && math.Abs(*out.Total-paid) > totalTolerance
	return out
}

func cleanLine(line ReceiptLine, candidates []string) (ReceiptLine, bool) {
	// Role first: a purchased item has a price. A line without one (a loyalty,
	// staff or contact line the model returned anyway) isn't kept at all.
	if line.PaidPrice <= 0 && (line.RegularPrice == nil || *line.RegularPrice <= 0) {
		return line, false
	}
	// Guard: a priced line that is really a card-terminal or label line.
	if nonItemReason(line.RawText) != "" || nonItemReason(line.Name) != "" {
		return line, false
	}
	if line.RawText = tidy(line.RawText); line.RawText == "" {
		return line, false
	}
	// A name that scrubs to nothing doesn't lose a priced product: it is shown
	// by its printed text, which is kept anyway, and flagged for review.
	if line.Name = scrubFreeText(line.Name, nameField); line.Name == "" {
		line.Name, line.Doubtful = line.RawText, true
	}

	switch line.Kind {
	case Deposit, Return:
		line.IsFood = false // nothing for the pantry
	default:
		line.Kind = Item
	}
	line.UnitPrice, line.RegularPrice, line.PaidPrice = rounded(line.UnitPrice), rounded(line.RegularPrice), roundTo(line.PaidPrice, 2)
	if line.Discount == nil || *line.Discount <= 0 {
		line.Discount = nil
		if line.RegularPrice != nil && *line.RegularPrice-line.PaidPrice > priceTolerance {
			// Both prices are there, so this is what was taken off. Without its label, one of them may be misread.
			line.Discount = rounded(new(*line.RegularPrice - line.PaidPrice))
			line.Doubtful = line.Doubtful || line.DiscountLabel == nil
		}
	}
	off := 0.0
	if line.Discount != nil {
		line.Discount = rounded(line.Discount)
		line.DiscountLabel = cleanText(line.DiscountLabel, labelField)
		off = *line.Discount
	} else {
		line.Discount, line.DiscountLabel = nil, nil
	}
	if line.RegularPrice != nil && math.Abs(*line.RegularPrice-off-line.PaidPrice) > priceTolerance {
		line.Doubtful = true
	}

	// The database wants a quantity above 0; "0 x" is a misread, not an amount.
	// Rounded first: 0.0004 is above 0 and still comes out as 0.
	if line.Quantity != nil {
		if q := roundTo(*line.Quantity, 3); q > 0 {
			line.Quantity = &q
			if line.Unit == nil { // a bare number is a count
				pc := "pc"
				line.Unit = &pc
			}
		} else {
			line.Quantity, line.Doubtful = nil, true
		}
	}
	if line.Quantity == nil {
		line.Unit = nil
	}
	if !amountsFit(line, off) {
		line.Doubtful = true
	}
	if line.PackSize != nil {
		if amount := roundTo(line.PackSize.Amount, 3); amount > 0 {
			line.PackSize = &PackSize{amount, line.PackSize.Unit}
		} else {
			line.PackSize = nil
		}
	}

	if line.ProductID != nil && !slices.Contains(candidates, *line.ProductID) {
		line.ProductID, line.Uncertain = nil, true // the model invented an id
	}
	if line.ProductID != nil {
		line.NewProductName = nil
	} else {
		name := line.Name
		if proposed := cleanText(line.NewProductName, nameField); proposed != nil {
			name = *proposed
		}
		line.NewProductName = &name
	}
	return line, true
}

// amountsFit says whether quantity times the price of one is the line's price, before its discount or after it. Weights
// are misread by a digit easily ("0,734 kg"), and "2 x" is overlooked.
func amountsFit(line ReceiptLine, off float64) bool {
	if line.Quantity == nil || line.UnitPrice == nil {
		return true
	}
	bought := *line.Quantity
	if *line.Unit == "g" || *line.Unit == "ml" { // the price is for a kilo or a litre
		bought /= 1000
	}
	// Scales weigh finer than they print.
	tolerance := priceTolerance + 0.0005**line.UnitPrice
	near := func(price float64) bool { return math.Abs(bought**line.UnitPrice-price) <= tolerance }
	return near(line.PaidPrice) || near(line.PaidPrice+off) || line.RegularPrice != nil && near(*line.RegularPrice)
}

func rounded(value *float64) *float64 {
	if value == nil {
		return nil
	}
	v := roundTo(*value, 2)
	return &v
}

// cleanText is the scrubbed text, or nil if nothing is left.
func cleanText(text *string, f field) *string {
	if text == nil {
		return nil
	}
	if clean := scrubFreeText(*text, f); clean != "" {
		return &clean
	}
	return nil
}

// CleanLineText is a line's text as printed, or "" when it isn't about something bought. For text that comes back from
// a phone: what is stored must be as clean as what was read.
func CleanLineText(text string) string {
	if nonItemReason(text) != "" {
		return ""
	}
	return tidy(text)
}

// CleanChain, CleanBranch, CleanLabel and CleanName remove personal data from what a person may have typed.
func CleanChain(text string) string  { return scrubFreeText(text, chainField) }
func CleanBranch(text string) string { return scrubFreeText(text, branchField) }
func CleanLabel(text string) string  { return scrubFreeText(text, labelField) }
func CleanName(text string) string   { return scrubFreeText(text, nameField) }
