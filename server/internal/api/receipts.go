package api

import (
	"cmp"
	"context"
	"crypto/sha256"
	"encoding/json"
	"errors"
	"math"
	"net/http"
	"regexp"
	"slices"
	"strconv"
	"strings"
	"sync"
	"time"

	"github.com/jackc/pgx/v5"
	"github.com/jackc/pgx/v5/pgtype"

	"github.com/traista-eugen/merinde/server/internal/ai"
	"github.com/traista-eugen/merinde/server/internal/ai/tasks"
	"github.com/traista-eugen/merinde/server/internal/allergy"
	"github.com/traista-eugen/merinde/server/internal/auth"
	"github.com/traista-eugen/merinde/server/internal/db"
)

const (
	// scanBody is the photos of one receipt together, as base64.
	scanBody = 6 << 20
	// scanTime is how long they may take to get here.
	scanTime = time.Minute
	// scansArriving is how many are taken in at the same time, because of the memory. One person sends one.
	scansArriving = 6
	maxLines      = 200
	// mostMoney is a million, in hundredths.
	mostMoney = 100_000_000
)

var (
	scanTooLarge   = &Problem{Status: http.StatusRequestEntityTooLarge, Code: "too_large", Message: "The photos of a receipt have at most 6 MB together as base64, and 2048 pixels on a side."}
	unknownProduct = Problem{Status: http.StatusNotFound, Code: "unknown_product", Message: "One of the products isn't there any more. Choose another."}
	receiptExists  = Problem{Status: http.StatusConflict, Code: "receipt_exists", Message: "This looks like a receipt that is already saved."}
)

// All money is in hundredths, bani or cents: whole numbers, never a fraction.

type product struct {
	ID   pgtype.UUID `json:"id"`
	Name string      `json:"name"`
}

// foundProduct has what the screen needs after a line is given another product.
type foundProduct struct {
	product
	Allergens []allergy.Allergen `json:"allergens"`
	Packs     []pack             `json:"packs"`
	TickedID  pgtype.UUID        `json:"ticked_id"`
}

type pack struct {
	Amount float64 `json:"amount"`
	Unit   string  `json:"unit"`
}

type shopName struct {
	Chain   *string `json:"chain"`
	Branch  *string `json:"branch"`
	Country *string `json:"country"`
}

// scannedLine is one line of a reading, for the person to check.
type scannedLine struct {
	Kind     string  `json:"kind"` // item, deposit or return
	RawText  string  `json:"raw_text"`
	Name     string  `json:"name"` // the product's, or the one a new product gets
	Quantity float64 `json:"quantity"`
	Unit     string  `json:"unit"`
	Pack     *pack   `json:"pack"`  // null: not known
	Packs    []pack  `json:"packs"` // sizes this product was seen in, to choose from
	// SharedPacks are those of them, and of Pack, that the photo or others gave. save_receipt() reads it from the kept
	// answer: what only this household said stays at home, also when it comes back in a later reading.
	SharedPacks []pack `json:"shared_packs"`
	// Paid is for the whole line, after Discount.
	Paid          int64    `json:"paid"`
	Discount      int64    `json:"discount"`
	DiscountLabel *string  `json:"discount_label"`
	LoyaltyCard   bool     `json:"loyalty_card"`
	IsFood        bool     `json:"is_food"`
	Uncertain     bool     `json:"uncertain"`
	Product       *product `json:"product"` // null: it will be a new one
	// Allergens are all that the receipt names, and HiddenAllergens those of them the product doesn't have. The phone
	// sends them back, so they aren't lost when it saves long after, or with another product.
	Allergens       []allergy.Allergen `json:"allergens"`
	HiddenAllergens []allergy.Allergen `json:"hidden_allergens"`
	// TickedID is what somebody ticked on the list that this seems to be, so it is in the pantry already.
	TickedID pgtype.UUID `json:"ticked_id"`
}

// tickedFood was ticked on the list around the day of a receipt, and no receipt stands for it yet.
type tickedFood struct {
	ID       pgtype.UUID `json:"id"`
	Name     string      `json:"name"`
	Quantity *float64    `json:"quantity"`
	Unit     *string     `json:"unit"`
	Level    *string     `json:"level"`
}

type scan struct {
	IsReceipt bool     `json:"is_receipt"`
	Shop      shopName `json:"shop"`
	Date      *string  `json:"date"`
	IsOld     bool     `json:"is_old"` // more than a year: the year may be misread
	Time      *string  `json:"time"`
	Currency  *string  `json:"currency"`
	Total     *int64   `json:"total"`
	// Difference is the total minus the lines: 0 when they add up, null without a total.
	Difference   *int64         `json:"difference"`
	Saved        int64          `json:"saved"`
	AlreadySaved *receiptInList `json:"already_saved"`
	Ticked       []tickedFood   `json:"ticked"`
	Lines        []scannedLine  `json:"lines"`
}

// arrivals are the receipts on their way here: one of each person, so that nobody with a slow network, or many of
// them, holds up the others for long.
type arrivals struct {
	mu     sync.Mutex
	people map[pgtype.UUID]bool
}

// enter takes a place. False: this person is sending one already, or too many others are.
func (a *arrivals) enter(person pgtype.UUID) (leave func(), ok bool) {
	a.mu.Lock()
	defer a.mu.Unlock()
	if a.people[person] || len(a.people) >= scansArriving {
		return nil, false
	}
	if a.people == nil {
		a.people = map[pgtype.UUID]bool{}
	}
	a.people[person] = true
	return func() {
		a.mu.Lock()
		defer a.mu.Unlock()
		delete(a.people, person)
	}, true
}

// scanReceipt reads the photos of one receipt. Nothing of them is kept, and nothing is saved before a person has
// checked it.
func (s *api) scanReceipt(w http.ResponseWriter, r *http.Request, session auth.Session) error {
	// First of all: whoever is refused below also has to finish, as the rest of the body is read before the answer goes out.
	control := http.NewResponseController(w)
	if err := errors.Join(control.SetReadDeadline(time.Now().Add(s.scanTime)), control.SetWriteDeadline(time.Now().Add(s.scanTime+aiWait))); err != nil {
		return err
	}
	// Before anything is taken in: only members scan.
	err := s.db.AsUser(r.Context(), session.User.ID, func(tx db.Tx) error {
		_, err := findMember(r.Context(), tx, session.User.ID)
		return err
	})
	if err != nil {
		return err
	}
	leave, ok := s.scans.enter(session.User.ID)
	if !ok {
		return unavailable
	}
	var body struct {
		aiOptions
		Photos [][]byte `json:"photos"`
	}
	err = readJSON(w, r, scanBody, &body)
	leave()
	if err == tooLarge {
		return scanTooLarge
	}
	if err != nil {
		return err
	}
	if err := body.check(); err != nil {
		return err
	}
	if len(body.Photos) < 1 || len(body.Photos) > 4 {
		return invalid("photos must be 1 to 4 JPEGs in base64, from the top of the receipt to the bottom.")
	}
	// What was asked is remembered without the photos themselves.
	asked := struct {
		aiOptions
		Photos [][32]byte
	}{aiOptions: body.aiOptions}
	var photos []ai.Part
	for _, raw := range body.Photos {
		picture, err := plainJPEG(raw)
		if err != nil {
			return err
		}
		asked.Photos = append(asked.Photos, sha256.Sum256(raw))
		photos = append(photos, ai.Part{Image: picture, Type: "image/jpeg"})
	}
	return s.askAI(w, r, session, body.ID, asked, func(ctx context.Context, m member) (save, error) {
		var candidates []tasks.Candidate
		err := s.db.AsUser(ctx, m.user, func(tx db.Tx) (err error) {
			candidates, err = receiptCandidates(ctx, tx, m)
			return err
		})
		if err != nil {
			return nil, err
		}
		read, err := tasks.ReadReceipt{
			Locale: body.locale(), Household: m.household.String(), Photos: photos, Candidates: candidates, Today: body.today(),
		}.Run(ctx, s.gateway)
		if err != nil {
			return nil, err
		}
		return func(ctx context.Context, tx db.Tx, m member) (any, error) {
			return completeScan(ctx, tx, m, read, *body.Today)
		}, nil
	})
}

// receiptCandidates are the products the AI may choose from: first what this household had last, then what is on most
// receipts.
func receiptCandidates(ctx context.Context, tx db.Tx, m member) ([]tasks.Candidate, error) {
	found, err := rows[product](ctx, tx, `
		with known as (
			select k.product_id, max(k.at) as at from (
				select product_id, updated_at as at from public.pantry_item where household_id = $1
				union all select product_id, updated_at from public.shopping_list_item where household_id = $1
				union all select product_id, updated_at from public.receipt_name where household_id = $1
			) k group by k.product_id
		), popular as (
			select product_id, count(*) as texts from public.product_alias group by product_id
		)
		select p.id, p.canonical_name as name
		from public.product p
		left join known k on k.product_id = p.id
		left join popular on popular.product_id = p.id
		order by k.at desc nulls last, popular.texts desc nulls last, p.canonical_name, p.id
		limit 300`, m.household)
	list := make([]tasks.Candidate, len(found))
	for i, p := range found {
		list[i] = tasks.Candidate{ID: p.ID.String(), Name: p.Name}
	}
	return list, err
}

// known is a product with what is needed to match a line to it.
type known struct {
	RawText    string
	Own        bool // this household said so
	ProductID  pgtype.UUID
	Name       string
	Allergens  []string
	PackAmount *float64
	PackUnit   *string
	PackIsRead bool // from a photo or others, not typed at home
}

func (k known) product() *product { return &product{k.ProductID, k.Name} }

func (k known) pack() *pack {
	if k.PackAmount == nil || k.PackUnit == nil {
		return nil
	}
	return &pack{*k.PackAmount, *k.PackUnit}
}

func (k known) allergens() []allergy.Allergen { return allergy.Tags(k.Name, k.Allergens) }

// lacks are those of the allergens that the product says nothing of. Allergies are strict: such a match is never made
// without asking.
func (k known) lacks(named []allergy.Allergen) []allergy.Allergen {
	has := k.allergens()
	return slices.DeleteFunc(slices.Clone(named), func(a allergy.Allergen) bool { return slices.Contains(has, a) })
}

// namedIn are the allergens that the texts name, and the tags.
func namedIn(texts []string, tags ...allergy.Allergen) []allergy.Allergen {
	for _, text := range texts {
		tags = append(tags, allergy.InName(text)...)
	}
	named := []allergy.Allergen{}
	for _, a := range allergy.All {
		if slices.Contains(tags, a) {
			named = append(named, a)
		}
	}
	return named
}

// completeScan matches the lines to products: by what their text meant before at this chain, first to this household
// and then to everyone, and only then by what the AI made of them.
func completeScan(ctx context.Context, tx db.Tx, m member, read tasks.Receipt, today day) (scan, error) {
	out := scan{
		IsReceipt: read.IsReceipt, Date: read.Date, Time: read.Time, Currency: read.Currency, Total: hundredths(read.Total),
		Shop: shopName{read.Shop.Chain, read.Shop.Branch, read.Shop.Country}, Ticked: []tickedFood{}, Lines: []scannedLine{},
	}
	if !read.IsReceipt {
		return out, nil
	}
	bought := today
	if read.Date != nil {
		if d, err := parseDay(*read.Date); err == nil {
			bought, out.IsOld = d, d.Time.Before(today.Time.AddDate(-1, 0, 0))
		}
	}
	// A chain we know is spelled our way, so its texts are found however the receipt writes it.
	if err := tx.QueryRow(ctx, `select coalesce(private.known_chain($1), $1)`, read.Shop.Chain).Scan(&out.Shop.Chain); err != nil {
		return out, err
	}
	if out.Shop.Country == nil && read.Currency != nil && *read.Currency == "RON" {
		out.Shop.Country = new("RO")
	}

	var keys, names, ids []string
	for _, line := range read.Lines {
		keys = append(keys, aliasKey(line.RawText))
		name := ""
		if line.NewProductName != nil && len([]rune(*line.NewProductName)) <= 80 {
			name = *line.NewProductName
		}
		names = append(names, name)
		if line.ProductID != nil {
			ids = append(ids, *line.ProductID)
		}
	}
	byText, err := rows[known](ctx, tx, `
		select n.raw_text, n.own, p.id as product_id, p.canonical_name as name, p.allergens, n.pack_amount, n.pack_unit, n.pack_is_read
		from (
			select raw_text, true as own, product_id, pack_amount, pack_unit, pack_is_read from public.receipt_name
			where household_id = $1 and chain = private.normalise_name($2) and raw_text = any ($3)
			union all
			select raw_text, false, product_id, pack_amount, pack_unit, true from public.product_alias
			where chain = private.normalise_name($2) and raw_text = any ($3)
		) n join public.product p on p.id = n.product_id
		order by n.own desc`, m.household, out.Shop.Chain, keys)
	if err != nil {
		return out, err
	}
	byID, err := productsByID(ctx, tx, ids)
	if err != nil {
		return out, err
	}
	byName, err := productsLike(ctx, tx, names)
	if err != nil {
		return out, err
	}

	paid := int64(0)
	var found, picked []pgtype.UUID // the AI's, where it differs
	for i, line := range read.Lines {
		l := scannedLine{
			Kind: line.Kind, RawText: line.RawText, Name: line.Name, Quantity: 1, Unit: "pc", Packs: []pack{}, SharedPacks: []pack{},
			Paid: *hundredths(&line.PaidPrice), DiscountLabel: line.DiscountLabel, LoyaltyCard: line.LoyaltyCardNeeded, IsFood: line.IsFood,
			Uncertain: line.Uncertain, Allergens: []allergy.Allergen{}, HiddenAllergens: []allergy.Allergen{},
		}
		if line.Discount != nil {
			l.Discount = *hundredths(line.Discount)
		}
		if line.Quantity != nil && line.Unit != nil {
			l.Quantity, l.Unit = *line.Quantity, *line.Unit
		} else {
			l.Uncertain, line.Doubtful = true, true
		}
		if line.PackSize != nil && l.Unit == "pc" {
			l.Pack = &pack{line.PackSize.Amount, line.PackSize.Unit}
			l.SharedPacks = append(l.SharedPacks, *l.Pack)
		}
		if l.Kind == tasks.Return {
			paid -= l.Paid
		} else {
			paid += l.Paid
		}
		out.Saved += l.Discount

		if l.Kind == tasks.Item {
			c := chooseProduct(line, keys[i], names[i], byText, byID, byName)
			l.Allergens = c.named
			if c.match != nil {
				l.Product, l.Name = c.match.product(), c.match.Name
				l.HiddenAllergens = c.match.lacks(c.named)
				if c.match.Own { // the household has answered what it is, so only the amounts can be in doubt
					l.Uncertain = line.Doubtful
				}
				l.Uncertain = l.Uncertain || !c.sure || len(l.HiddenAllergens) > 0
				if l.Pack == nil && l.Unit == "pc" {
					if l.Pack = c.match.pack(); l.Pack != nil && c.match.PackIsRead {
						l.SharedPacks = append(l.SharedPacks, *l.Pack)
					}
				}
				found = append(found, c.match.ProductID)
				if c.picked != nil {
					picked = append(picked, c.picked.ProductID)
				}
			} else if line.NewProductName != nil {
				l.Name = *line.NewProductName
			}
			if c.picked != nil && l.IsFood {
				l.TickedID = c.picked.ProductID // the product for now, see below
			}
		}
		out.Lines = append(out.Lines, l)
	}
	if out.Total != nil {
		out.Difference = new(*out.Total - paid)
	}

	packs, shared, err := packsOf(ctx, tx, m, found)
	if err != nil {
		return out, err
	}
	ticks, err := ticksOf(ctx, tx, m, append(found, picked...), bought)
	if err != nil {
		return out, err
	}
	for i := range out.Lines {
		l := &out.Lines[i]
		pickedProduct := l.TickedID
		l.TickedID = pgtype.UUID{}
		if l.Product == nil {
			continue
		}
		l.Packs = packs[l.Product.ID]
		l.SharedPacks = append(l.SharedPacks, shared[l.Product.ID]...)
		if l.IsFood {
			// What the AI takes it for may be how the household calls it: "Lapte" is ticked, and this is "Lapte Zuzu".
			if l.TickedID = ticks[l.Product.ID]; !l.TickedID.Valid {
				l.TickedID = ticks[pickedProduct]
			}
		}
	}
	if out.Ticked, err = rows[tickedFood](ctx, tx, `
		select e.id, p.canonical_name as name, e.change as quantity, e.unit, e.level
		from private.open_ticks($1, null) e join public.product p on p.id = e.product_id
		where private.is_near(e.occurred_at, $2) order by p.canonical_name, e.occurred_at, e.id limit 100`, m.household, bought.Date); err != nil {
		return out, err
	}
	linkByName(&out, read.Lines)
	out.AlreadySaved, err = alreadySaved(ctx, tx, m, out)
	return out, err
}

// linkByName is for lines that no product links to what was ticked: "Lapte" is on the list, and the AI knows this line
// as the product "Lapte Zuzu", whose plain name is "Lapte". What another product was linked to already stays with that.
func linkByName(out *scan, read []tasks.ReceiptLine) {
	what := func(l scannedLine) string {
		if l.Product != nil {
			return l.Product.ID.String()
		}
		return allergy.Normalize(l.Name)
	}
	taken := map[pgtype.UUID]string{}
	for _, l := range out.Lines {
		if l.TickedID.Valid {
			taken[l.TickedID] = what(l)
		}
	}
	for i := range out.Lines {
		l := &out.Lines[i]
		plain := allergy.Normalize(read[i].Name)
		if l.TickedID.Valid || l.Kind != tasks.Item || !l.IsFood || plain == "" {
			continue
		}
		for _, t := range out.Ticked {
			if by, ok := taken[t.ID]; allergy.Normalize(t.Name) == plain && (!ok || by == what(*l)) {
				l.TickedID, taken[t.ID] = t.ID, what(*l)
				break
			}
		}
	}
}

// choice is what a line seems to be.
type choice struct {
	match  *known // nil when nothing fits
	picked *known // the AI's, when that is another one
	sure   bool   // false: somebody has to look at it
	// named are the allergens on the receipt: in its text, in what the AI wrote it out as, and of what the AI picked.
	named []allergy.Allergen
}

func chooseProduct(line tasks.ReceiptLine, key, name string, byText []known, byID map[string]known, byName map[string]likely) (c choice) {
	c.named = namedIn([]string{line.RawText, line.Name, name})
	if line.ProductID != nil {
		if k, ok := byID[*line.ProductID]; ok {
			c.picked = &k
			c.named = namedIn(nil, append(c.named, k.allergens()...)...)
		}
	}
	hiding := false            // what the text means for everyone doesn't have the allergens
	for _, k := range byText { // the household's own first
		if key == "" || k.RawText != key {
			continue
		}
		if !k.Own && len(k.lacks(c.named)) > 0 {
			hiding = true
			continue
		}
		c.match = &k
		switch {
		case c.picked != nil && c.picked.ProductID == k.ProductID:
			c.picked, c.sure = nil, true
		case k.Own:
			c.sure = true
		case c.picked != nil:
			c.sure = false
		default:
			c.sure = name == "" || shareWord(k.Name, name)
		}
		return c
	}
	if line.ProductID != nil {
		c.match, c.picked, c.sure = c.picked, nil, !hiding
		return c
	}
	if k, ok := byName[name]; ok && name != "" && len(k.lacks(c.named)) == 0 {
		c.match, c.sure = &k.known, k.exact
	}
	return c
}

// shareWord says whether two names have a word in common. "Kinder Bueno" and "Baton" don't.
func shareWord(a, b string) bool {
	words := strings.Fields(allergy.Normalize(a))
	return slices.ContainsFunc(strings.Fields(allergy.Normalize(b)), func(word string) bool { return slices.Contains(words, word) })
}

func productsByID(ctx context.Context, tx db.Tx, ids []string) (map[string]known, error) {
	found, err := rows[known](ctx, tx, `
		select '' as raw_text, false as own, id as product_id, canonical_name as name, allergens, null::numeric as pack_amount, null::text as pack_unit,
			false as pack_is_read
		from public.product where id = any ($1::uuid[])`, ids)
	byID := map[string]known{}
	for _, k := range found {
		byID[k.ProductID.String()] = k
	}
	return byID, err
}

type likely struct {
	known
	exact bool
}

// productsLike looks for products with these names or nearly, by the name that was asked.
func productsLike(ctx context.Context, tx db.Tx, names []string) (map[string]likely, error) {
	byName := map[string]likely{}
	names = slices.Compact(slices.Sorted(slices.Values(names)))
	names = slices.DeleteFunc(names, func(name string) bool { return name == "" })
	for some := range slices.Chunk(names, 60) { // as many as match_products() takes
		type hit struct {
			Ordinal   int
			ProductID pgtype.UUID
			Name      string
			Allergens []string
		}
		found, err := rows[hit](ctx, tx, `
			select f.ordinal, f.product_id, p.canonical_name as name, p.allergens
			from public.match_products($1) f join public.product p on p.id = f.product_id
			where f.score >= 0.7`, some)
		if err != nil {
			return nil, err
		}
		for _, h := range found {
			asked := some[h.Ordinal-1]
			byName[asked] = likely{
				known{ProductID: h.ProductID, Name: h.Name, Allergens: h.Allergens},
				allergy.Normalize(asked) == allergy.Normalize(h.Name),
			}
		}
	}
	return byName, nil
}

// packsOf are the sizes the household and the others know of these products, the most common first; shared are those that
// not only somebody at home said.
func packsOf(ctx context.Context, tx db.Tx, m member, products []pgtype.UUID) (packs, shared map[pgtype.UUID][]pack, err error) {
	type seen struct {
		ProductID pgtype.UUID
		Amount    float64
		Unit      string
		IsShared  bool
	}
	found, err := rows[seen](ctx, tx, `
		select product_id, pack_amount as amount, pack_unit as unit, bool_or(is_shared) as is_shared from (
			select product_id, pack_amount, pack_unit, pack_is_read as is_shared from public.receipt_name where household_id = $1 and product_id = any ($2)
			union all select product_id, pack_amount, pack_unit, true from public.product_alias where product_id = any ($2)
			union all select product_id, pack_amount, pack_unit, true from public.price_observation where product_id = any ($2)
		) p where pack_amount is not null
		group by 1, 2, 3 order by count(*) desc, 2, 3`, m.household, products)
	packs, shared = map[pgtype.UUID][]pack{}, map[pgtype.UUID][]pack{}
	for _, id := range products {
		packs[id] = []pack{}
	}
	for _, p := range found {
		if len(packs[p.ProductID]) < 4 {
			packs[p.ProductID] = append(packs[p.ProductID], pack{p.Amount, p.Unit})
			if p.IsShared {
				shared[p.ProductID] = append(shared[p.ProductID], pack{p.Amount, p.Unit})
			}
		}
	}
	return packs, shared, err
}

// ticksOf says which of these products were ticked on the list around a day.
func ticksOf(ctx context.Context, tx db.Tx, m member, products []pgtype.UUID, bought day) (map[pgtype.UUID]pgtype.UUID, error) {
	found, err := rows[struct{ ID, Tick pgtype.UUID }](ctx, tx, `
		select id, private.ticked_food($1, id, $3) as tick from unnest($2::uuid[]) as id`, m.household, products, bought.Date)
	ticks := map[pgtype.UUID]pgtype.UUID{}
	for _, f := range found {
		ticks[f.ID] = f.Tick
	}
	return ticks, err
}

// alreadySaved finds a receipt that looks like the same paper, as save_receipt() does.
func alreadySaved(ctx context.Context, tx db.Tx, m member, s scan) (*receiptInList, error) {
	if s.Date == nil || s.Total == nil {
		return nil, nil
	}
	found, err := row[receiptInList](ctx, tx, `
		select `+receiptColumns+` from public.receipt r left join public.shop s on s.id = r.shop_id
		where r.household_id = $1 and r.purchased_on = $2::date and r.total * 100 = $3 and ($4::text is null or r.currency = $4)
			and ($5::text is null or s.id is null or private.normalise_name(s.chain) = private.normalise_name($5))
			and ($6::time is null or r.purchased_time is null or r.purchased_time = $6::time)
		order by r.created_at, r.id limit 1`, m.household, *s.Date, *s.Total, s.Currency, s.Shop.Chain, s.Time)
	if err == gone {
		return nil, nil
	}
	return found, err
}

func hundredths(amount *float64) *int64 {
	if amount == nil {
		return nil
	}
	return new(int64(math.Round(*amount * 100)))
}

// --- Saved receipts ---

type receiptInList struct {
	ID        pgtype.UUID `json:"id"`
	Chain     *string     `json:"chain"`
	Branch    *string     `json:"branch"`
	Date      pgtype.Date `json:"date"`
	Time      *string     `json:"time"`
	Currency  string      `json:"currency"`
	Total     int64       `json:"total"`
	Saved     int64       `json:"saved"`
	Items     int         `json:"items"`
	CreatedBy pgtype.UUID `json:"created_by"`
	CreatedAt stamp       `json:"created_at"`
}

// Of a receipt r and its shop s.
const receiptColumns = `r.id, s.chain, r.branch, r.purchased_on as date, to_char(r.purchased_time, 'HH24:MI') as time, r.currency,
	(r.total * 100)::bigint as total, r.created_by, r.created_at,
	(select coalesce(sum(l.discount) * 100, 0)::bigint from public.receipt_line l where l.receipt_id = r.id) as saved,
	(select count(*) from public.receipt_line l where l.receipt_id = r.id and l.kind = 'item') as items`

type savedLine struct {
	Kind          string      `json:"kind"`
	RawText       string      `json:"raw_text"`
	Name          string      `json:"name"`
	ProductID     pgtype.UUID `json:"product_id"`
	Quantity      float64     `json:"quantity"`
	Unit          string      `json:"unit"`
	PackAmount    *float64    `json:"-"`
	PackUnit      *string     `json:"-"`
	Pack          *pack       `json:"pack" db:"-"`
	Paid          int64       `json:"paid"`
	Discount      int64       `json:"discount"`
	DiscountLabel *string     `json:"discount_label"`
	LoyaltyCard   bool        `json:"loyalty_card"`
	IsFood        bool        `json:"is_food"`
	UnitPrice     *int64      `json:"unit_price"` // per PriceUnit; null: the pack size isn't known
	PriceUnit     *string     `json:"price_unit"` // kg, l or pc
	NotTicked     bool        `json:"not_ticked"`
	Pantry        *string     `json:"pantry"` // added, from_list (it was there already) or null
}

type savedReceipt struct {
	receiptInList
	Country    *string     `json:"country"`
	Difference int64       `json:"difference"`
	Lines      []savedLine `json:"lines"`
}

func (s *api) receipts(w http.ResponseWriter, r *http.Request, session auth.Session) error {
	limit := 30
	var err error
	if text := r.URL.Query().Get("limit"); text != "" {
		if limit, err = strconv.Atoi(text); err != nil || limit < 1 || limit > 100 {
			return invalid("limit must be 1 to 100.")
		}
	}
	var before pgtype.UUID
	if text := r.URL.Query().Get("before"); text != "" {
		if len(text) != 36 || before.Scan(text) != nil {
			return invalid("before must be the id of the last receipt you have.")
		}
	}
	return s.asMember(w, r, session, func(ctx context.Context, tx db.Tx, m member) (any, error) {
		if before.Valid {
			if err := mustExist(ctx, tx, `select from public.receipt where id = $1 and household_id = $2`, before, m.household); err != nil {
				return nil, err
			}
		}
		// One more than asked, to know whether there are others.
		list, err := rows[receiptInList](ctx, tx, `
			select `+receiptColumns+` from public.receipt r left join public.shop s on s.id = r.shop_id
			where r.household_id = $1 and ($2::uuid is null or (r.purchased_on, r.created_at, r.id) <
				(select l.purchased_on, l.created_at, l.id from public.receipt l where l.id = $2))
			order by r.purchased_on desc, r.created_at desc, r.id desc limit $3`, m.household, before, limit+1)
		if err != nil {
			return nil, err
		}
		more := len(list) > limit
		return map[string]any{"receipts": list[:min(len(list), limit)], "more": more}, nil
	})
}

func (s *api) receipt(w http.ResponseWriter, r *http.Request, session auth.Session) error {
	id, err := pathID(r)
	if err != nil {
		return err
	}
	return s.asMember(w, r, session, func(ctx context.Context, tx db.Tx, m member) (any, error) {
		return findReceipt(ctx, tx, m, id)
	})
}

func findReceipt(ctx context.Context, tx db.Tx, m member, id pgtype.UUID) (*savedReceipt, error) {
	head, err := row[receiptInList](ctx, tx, `
		select `+receiptColumns+` from public.receipt r left join public.shop s on s.id = r.shop_id
		where r.id = $1 and r.household_id = $2`, id, m.household)
	if err != nil {
		return nil, err
	}
	out := savedReceipt{receiptInList: *head}
	err = tx.QueryRow(ctx, `select s.country from public.receipt r left join public.shop s on s.id = r.shop_id where r.id = $1`, id).Scan(&out.Country)
	if err != nil {
		return nil, err
	}
	out.Lines, err = rows[savedLine](ctx, tx, `
		select l.kind, l.raw_text, coalesce(p.canonical_name, l.name, l.raw_text) as name, l.product_id, l.quantity, l.unit,
			l.pack_amount, l.pack_unit, (l.paid * 100)::bigint as paid, (l.discount * 100)::bigint as discount, l.discount_label,
			l.loyalty_card, l.is_food, l.not_ticked, round(l.paid * 100 / a.amount)::bigint as unit_price, a.price_unit,
			(select case when e.shopping_list_item_id is null then 'added' else 'from_list' end
			 from public.pantry_event e where e.id = l.pantry_event_id) as pantry
		from public.receipt_line l
		left join public.product p on p.id = l.product_id
		left join lateral private.line_amount(l.quantity, l.unit, l.pack_amount, l.pack_unit) a on l.kind = 'item'
		where l.receipt_id = $1 order by l.line_no`, id)
	if err != nil {
		return nil, err
	}
	out.Difference = out.Total
	for i := range out.Lines {
		l := &out.Lines[i]
		l.Pack = known{PackAmount: l.PackAmount, PackUnit: l.PackUnit}.pack()
		if l.Kind == tasks.Return {
			out.Difference += l.Paid
		} else {
			out.Difference -= l.Paid
		}
	}
	return &out, nil
}

// checkedReceipt is what a person made of a reading, or typed.
type checkedReceipt struct {
	// RequestID is the reading it comes from. Only what that read is shared with other households.
	RequestID  pgtype.UUID   `json:"request_id"`
	SaveAnyway bool          `json:"save_anyway"`
	Shop       shopName      `json:"shop"`
	Date       *day          `json:"date"`
	Time       *clock        `json:"time"`
	Currency   string        `json:"currency"`
	Total      *int64        `json:"total"`
	Lines      []checkedLine `json:"lines"`
}

type checkedLine struct {
	Kind          string      `json:"kind"`
	RawText       string      `json:"raw_text"`
	ProductID     pgtype.UUID `json:"product_id"`
	Name          string      `json:"name"`
	Quantity      *float64    `json:"quantity"`
	Unit          string      `json:"unit"`
	Pack          *pack       `json:"pack"`
	Paid          *int64      `json:"paid"`
	Discount      int64       `json:"discount"`
	DiscountLabel *string     `json:"discount_label"`
	LoyaltyCard   bool        `json:"loyalty_card"`
	IsFood        *bool       `json:"is_food"` // true when it isn't sent
	Pantry        *bool       `json:"pantry"`  // the same
	TickedID      pgtype.UUID `json:"ticked_id"`
	NotTicked     bool        `json:"not_ticked"` // "It isn't that one": more food than what was ticked
	// As the reading gave them.
	Allergens       []allergy.Allergen `json:"allergens"`
	HiddenAllergens []allergy.Allergen `json:"hidden_allergens"`
}

// receiptToSave is the JSON that save_receipt() takes.
type receiptToSave struct {
	RequestID  *string      `json:"request_id"`
	SaveAnyway bool         `json:"save_anyway"`
	Chain      *string      `json:"chain"`
	Country    string       `json:"country"`
	Currency   string       `json:"currency"`
	Branch     *string      `json:"branch"`
	Date       string       `json:"date"`
	Time       *clock       `json:"time"`
	Total      int64        `json:"total"`
	Lines      []lineToSave `json:"lines"`
}

type lineToSave struct {
	Kind          string             `json:"kind"`
	RawText       string             `json:"raw_text"`
	Key           string             `json:"key"`
	Name          string             `json:"name"`
	ProductID     *string            `json:"product_id"`
	Quantity      float64            `json:"quantity"`
	Unit          string             `json:"unit"`
	PackAmount    *float64           `json:"pack_amount"`
	PackUnit      *string            `json:"pack_unit"`
	Paid          int64              `json:"paid"`
	Discount      int64              `json:"discount"`
	DiscountLabel *string            `json:"discount_label"`
	LoyaltyCard   bool               `json:"loyalty_card"`
	IsFood        bool               `json:"is_food"`
	Pantry        bool               `json:"pantry"`
	TickedID      *string            `json:"ticked_id"`
	NotTicked     bool               `json:"not_ticked"`
	Allergens     []allergy.Allergen `json:"allergens"`
	OfProduct     []allergy.Allergen `json:"of_product"`
	HidesAllergen bool               `json:"hides_allergen"`
}

var (
	threeLetters = regexp.MustCompile(`^[A-Z]{3}$`)
	twoLetters   = regexp.MustCompile(`^[A-Z]{2}$`)
	units        = []string{"g", "kg", "ml", "l", "pc"}
)

// clean checks a receipt and takes personal data out once more: this is text a phone sent, not what the AI read.
func (c checkedReceipt) clean() (receiptToSave, error) {
	out := receiptToSave{SaveAnyway: c.SaveAnyway, Currency: c.Currency, Time: c.Time, Lines: []lineToSave{}}
	if c.Date == nil || c.Total == nil {
		return out, invalid("A receipt needs a date, such as 2026-10-30, and a total in bani or cents.")
	}
	if *c.Total < 0 || *c.Total > mostMoney {
		return out, invalid("total must be 0 to %d.", mostMoney)
	}
	if !threeLetters.MatchString(c.Currency) {
		return out, invalid("currency must be a code such as RON.")
	}
	if len(c.Lines) > maxLines {
		return out, invalid("At most %d lines.", maxLines)
	}
	out.Date, out.Total = c.Date.Time.Format(time.DateOnly), *c.Total
	if c.RequestID.Valid {
		out.RequestID = new(c.RequestID.String())
	}
	out.Chain = short(c.Shop.Chain, tasks.CleanChain, 60)
	out.Branch = short(c.Shop.Branch, tasks.CleanBranch, 80)
	switch {
	case c.Shop.Country != nil && twoLetters.MatchString(*c.Shop.Country):
		out.Country = *c.Shop.Country
	case c.Shop.Country == nil && c.Currency == "RON":
		out.Country = "RO"
	case c.Shop.Country != nil || out.Chain != nil:
		return out, invalid("shop.country must be a code such as RO. It can be left out only with RON.")
	}
	for i, l := range c.Lines {
		line, err := l.clean()
		if err != nil {
			return out, invalid("Line %d: %s", i+1, problemFor(err).Message)
		}
		out.Lines = append(out.Lines, line)
	}
	return out, nil
}

func short(text *string, clean func(string) string, most int) *string {
	if text == nil {
		return nil
	}
	if t := cut(clean(*text), most); t != "" {
		return &t
	}
	return nil
}

func cut(text string, most int) string {
	letters := []rune(text)
	return strings.TrimSpace(string(letters[:min(len(letters), most)]))
}

func (l checkedLine) clean() (lineToSave, error) {
	out := lineToSave{
		Kind: cmp.Or(l.Kind, tasks.Item), Unit: cmp.Or(l.Unit, "pc"), Quantity: 1, Discount: l.Discount, LoyaltyCard: l.LoyaltyCard,
		RawText: tasks.CleanLineText(cut(l.RawText, 200)), Name: cut(tasks.CleanName(l.Name), 80),
		DiscountLabel: short(l.DiscountLabel, tasks.CleanLabel, 60),
		Allergens:     slices.Concat(l.Allergens, l.HiddenAllergens), OfProduct: []allergy.Allergen{},
	}
	for _, a := range out.Allergens {
		if !slices.Contains(allergy.All, a) {
			return out, invalid("allergens must be codes as the reading gave them.")
		}
	}
	if !slices.Contains([]string{tasks.Item, tasks.Deposit, tasks.Return}, out.Kind) {
		return out, invalid("kind must be item, deposit or return.")
	}
	if !slices.Contains(units, out.Unit) {
		return out, invalid("unit must be g, kg, ml, l or pc.")
	}
	if l.Quantity != nil {
		out.Quantity = math.Round(*l.Quantity*1000) / 1000
	}
	if out.Quantity <= 0 || out.Quantity > 100_000 {
		return out, invalid("quantity must be above 0, and at most 100000.")
	}
	if l.Pack != nil {
		amount := math.Round(l.Pack.Amount*1000) / 1000
		if !slices.Contains(units, l.Pack.Unit) || amount <= 0 || amount > 100_000 {
			return out, invalid("pack must have an amount above 0 and a unit.")
		}
		if out.Unit == "pc" { // what is weighed has no pack
			out.PackAmount, out.PackUnit = &amount, &l.Pack.Unit
		}
	}
	if l.Paid == nil || *l.Paid < 0 || *l.Paid > mostMoney || l.Discount < 0 || l.Discount > mostMoney {
		return out, invalid("paid and discount must be whole numbers from 0 to %d, in bani or cents.", mostMoney)
	}
	out.Paid = *l.Paid
	if l.NotTicked && l.TickedID.Valid {
		return out, invalid("not_ticked and ticked_id can't go together.")
	}
	if out.Kind == tasks.Item {
		out.IsFood = l.IsFood == nil || *l.IsFood
		out.Pantry = out.IsFood && (l.Pantry == nil || *l.Pantry)
		if l.ProductID.Valid {
			out.ProductID = new(l.ProductID.String())
		} else if out.Name == "" { // such as a barcode, which is no reason to refuse the whole receipt
			if out.Name = cut(out.RawText, 80); out.Name == "" {
				return out, invalid("an item needs a product_id or a name.")
			}
		}
		if l.TickedID.Valid {
			out.TickedID = new(l.TickedID.String())
		}
		out.NotTicked = l.NotTicked
		out.Key = aliasKey(out.RawText)
	}
	return out, nil
}

// saveReceipt saves a receipt once, whatever is sent again: the id is the phone's.
func (s *api) saveReceipt(w http.ResponseWriter, r *http.Request, session auth.Session) error {
	id, err := pathID(r)
	if err != nil {
		return err
	}
	var body checkedReceipt
	if err := readJSON(w, r, dataBody, &body); err != nil {
		return err
	}
	receipt, err := body.clean()
	if err != nil {
		return err
	}
	return s.asMember(w, r, session, func(ctx context.Context, tx db.Tx, m member) (any, error) {
		if err := nameAllergens(ctx, tx, body.RequestID, receipt.Lines); err != nil {
			return nil, err
		}
		sent, err := json.Marshal(receipt)
		if err != nil {
			return nil, err
		}
		var result string
		var which pgtype.UUID
		err = tx.QueryRow(ctx, `select r ->> 'result', (r ->> 'id')::uuid from public.save_receipt($1, $2, $3) r`, m.household, id, sent).
			Scan(&result, &which)
		if err != nil {
			return nil, err
		}
		switch result {
		case "exists":
			p := receiptExists
			p.About = which.String()
			return nil, &p
		case "deleted":
			return nil, gone
		}
		return findReceipt(ctx, tx, m, id)
	})
}

// nameAllergens adds what the receipt says, whatever product was chosen: in the text, in a name somebody typed, and in
// what the reading made of it, as "UNT ARAH." only says peanuts once it is written out. Together with what the phone
// sent back, as the reading is gone after a day.
func nameAllergens(ctx context.Context, tx db.Tx, reading pgtype.UUID, lines []lineToSave) error {
	var read scan
	var answer json.RawMessage
	err := tx.QueryRow(ctx, `select answer from public.ai_request where user_id = auth.uid() and id = $1`, reading).Scan(&answer)
	if err != nil && !errors.Is(err, pgx.ErrNoRows) {
		return err
	}
	if answer != nil {
		_ = json.Unmarshal(answer, &read) // another request's answer has no lines
	}
	var ids []string
	for _, l := range lines {
		if l.ProductID != nil {
			ids = append(ids, *l.ProductID)
		}
	}
	products, err := productsByID(ctx, tx, ids)
	if err != nil {
		return err
	}
	for i := range lines {
		l := &lines[i]
		texts := []string{l.RawText}
		if l.ProductID == nil {
			texts = append(texts, l.Name)
		}
		for _, was := range read.Lines {
			if was.RawText == l.RawText && l.RawText != "" {
				l.Allergens = slices.Concat(l.Allergens, was.Allergens)
			}
		}
		l.Allergens = namedIn(texts, l.Allergens...)
		if l.ProductID != nil {
			p, ok := products[*l.ProductID]
			if !ok {
				problem := unknownProduct
				problem.About = *l.ProductID
				return &problem
			}
			l.OfProduct = p.allergens()
			l.HidesAllergen = len(p.lacks(l.Allergens)) > 0
		}
	}
	return nil
}

func (s *api) deleteReceipt(w http.ResponseWriter, r *http.Request, session auth.Session) error {
	id, err := pathID(r)
	if err != nil {
		return err
	}
	pantry := r.URL.Query().Get("pantry")
	if pantry != "" && pantry != "undo" {
		return invalid("pantry must be undo, or left out.")
	}
	return s.asMember(w, r, session, func(ctx context.Context, tx db.Tx, m member) (any, error) {
		_, err := tx.Exec(ctx, `select public.delete_receipt($1, $2)`, id, pantry == "undo")
		return nil, err
	})
}

// products finds a product to correct a line with. `date` is the receipt's, for what was ticked around it.
func (s *api) products(w http.ResponseWriter, r *http.Request, session auth.Session) error {
	query, err := text("q", r.URL.Query().Get("q"), 80)
	if err != nil {
		return err
	}
	bought, err := parseDay(cmp.Or(r.URL.Query().Get("date"), time.Now().UTC().Format(time.DateOnly)))
	if err != nil {
		return invalid("date must be a day such as 2026-10-30.")
	}
	return s.asMember(w, r, session, func(ctx context.Context, tx db.Tx, m member) (any, error) {
		found, err := rows[struct {
			ID        pgtype.UUID
			Name      string
			Allergens []string
		}](ctx, tx, `
			select f.id, f.canonical_name as name, p.allergens
			from public.search_products($1, 20) with ordinality as f (id, canonical_name, n) join public.product p on p.id = f.id
			order by f.n`, query)
		if err != nil {
			return nil, err
		}
		ids := make([]pgtype.UUID, len(found))
		for i, f := range found {
			ids[i] = f.ID
		}
		packs, _, err := packsOf(ctx, tx, m, ids)
		if err != nil {
			return nil, err
		}
		ticks, err := ticksOf(ctx, tx, m, ids, bought)
		if err != nil {
			return nil, err
		}
		list := make([]foundProduct, len(found))
		for i, f := range found {
			list[i] = foundProduct{product{f.ID, f.Name}, allergy.Tags(f.Name, f.Allergens), packs[f.ID], ticks[f.ID]}
		}
		return map[string][]foundProduct{"products": list}, nil
	})
}

// --- The text of a line ---

// money is a price as printed: "8,29", "1.234,56" or "1,234.56".
const money = `(?:\d+[.,]\d{2}|\d{1,3}(?:\.\d{3})+,\d{2}|\d{1,3}(?:,\d{3})+\.\d{2})`

var (
	// "2 x 5,49", "2 BUC X 5,49", "0,456 kg x 12,99", "1.000 * 4.99"
	timesPrice = regexp.MustCompile(`(?:^|\s)\d+(?:[.,]\d+)?\s*(?:buc|bucati|kg|g|l|ml|pcs)?\.?\s*[x*×]\s*` + money + `(?:\s*(?:lei|ron|eur|€))?(?:\s*/\s*(?:buc|kg|l))?(?:\s|=|$)`)
	// "2 x " in front
	timesFirst = regexp.MustCompile(`^\s*\d+\s*(?:buc\.?)?\s*[x*×]\s+`)
	// Scales print three decimals: "0,456 kg".
	weighed = regexp.MustCompile(`(?:^|\s)\d+[.,]\d{3}\s*kg(?:\s|$)`)
	// "8,29", "-3,00lei", "16,58A" with the letter of its VAT
	price    = regexp.MustCompile(`^[-+]?` + money + `(?:lei|ron|eur|€)?[a-e*]?$`)
	currency = regexp.MustCompile(`^(?:lei|ron|eur|€)$`)
	vat      = regexp.MustCompile(`^[a-e*]$`)
	vatRate  = regexp.MustCompile(`^\d{1,2}(?:[.,]\d{1,2})?%$`)
	size     = regexp.MustCompile(`^(?:kg|g|gr|ml|cl|l|%)$`)
)

// aliasKey is the part of a line that names the product, the same however much was bought and whatever it cost:
// "SMANTANA 20% 400G 2 x 8,29 16,58 A" is "smantana 20 400g". Sizes stay, as they tell products apart.
func aliasKey(raw string) string {
	text := strings.ToLower(raw)
	text = timesPrice.ReplaceAllString(text, " ")
	text = timesFirst.ReplaceAllString(text, " ")
	text = weighed.ReplaceAllString(text, " ")
	var kept []string
	for words := strings.Fields(text); len(words) > 0; {
		word := words[0]
		words = words[1:]
		if !price.MatchString(word) || len(words) > 0 && size.MatchString(words[0]) { // "1,50 l" is a size
			kept = append(kept, word)
			continue
		}
		for _, part := range []*regexp.Regexp{currency, vat, vatRate} {
			if len(words) > 0 && part.MatchString(words[0]) {
				words = words[1:]
			}
		}
	}
	return cut(allergy.Normalize(strings.Join(kept, " ")), 200)
}

// --- The photo ---

// plainJPEG is a JPEG without what isn't the picture: a phone may leave the place and time it was taken in it.
func plainJPEG(raw []byte) ([]byte, error) {
	bad := invalid("Each photo must be a whole JPEG.")
	if len(raw) < 4 || raw[0] != 0xFF || raw[1] != 0xD8 {
		return nil, bad
	}
	out := append(make([]byte, 0, len(raw)), 0xFF, 0xD8)
	sized := false
	for at := 2; ; {
		if at+1 >= len(raw) || raw[at] != 0xFF {
			return nil, bad
		}
		marker := raw[at+1]
		if marker == 0xFF { // padding
			at++
			continue
		}
		if marker == 0xD9 { // the end; what follows isn't the picture
			if !sized {
				return nil, bad
			}
			return append(out, 0xFF, 0xD9), nil
		}
		if at+3 >= len(raw) {
			return nil, bad
		}
		end := at + 2 + int(raw[at+2])<<8 + int(raw[at+3])
		if end > len(raw) || end < at+4 {
			return nil, bad
		}
		isMeta := marker >= 0xE1 && marker <= 0xEF && marker != 0xEE || marker == 0xFE // all but JFIF and Adobe's colours
		if marker >= 0xC0 && marker <= 0xCF && marker != 0xC4 && marker != 0xC8 && marker != 0xCC {
			if end < at+9 {
				return nil, bad
			}
			height, width := int(raw[at+5])<<8+int(raw[at+6]), int(raw[at+7])<<8+int(raw[at+8])
			if height == 0 || width == 0 {
				return nil, bad
			}
			if height > 2048 || width > 2048 {
				return nil, scanTooLarge
			}
			sized = true
		}
		if marker == 0xDA { // the picture itself runs to the next marker
			for end+1 < len(raw) && !(raw[end] == 0xFF && raw[end+1] != 0 && (raw[end+1] < 0xD0 || raw[end+1] > 0xD7)) {
				end++
			}
		}
		if !isMeta {
			out = append(out, raw[at:end]...)
		}
		at = end
	}
}
