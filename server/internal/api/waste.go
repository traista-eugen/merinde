package api

import (
	"cmp"
	"context"
	"net/http"
	"slices"
	"strings"
	"time"

	"github.com/jackc/pgx/v5/pgtype"

	"github.com/traista-eugen/merinde/server/internal/auth"
	"github.com/traista-eugen/merinde/server/internal/db"
)

// Food waste (#34): what was thrown away and what it had cost. The rules: docs/architecture.md, "Food waste".

// lowShare is how much of a pack is left of food that is tracked roughly and was low.
const lowShare = 0.5

// thrown is some food that somebody threw away.
type thrown struct {
	On        day
	ProductID pgtype.UUID
	Name      string
	Amount    *float64 // nil for food that is tracked roughly
	Unit      *string
	WasLow    bool
	Paid      *float64 // what this very food had cost, from its receipt
}

// estimate is what it would cost by the prices seen nearest to that day: the one in the middle. Nil without any.
func (t listed) estimate(prices []seen, on day) *float64 {
	amounts := t.amounts(prices)
	nearest := time.Duration(-1)
	var costs []float64
	for _, p := range prices {
		amount, ok := amounts[p.PriceUnit]
		if !ok {
			continue
		}
		away := p.Week.Time.Sub(on.Time).Abs()
		if nearest >= 0 && away > nearest {
			continue
		}
		if away != nearest {
			nearest, costs = away, nil
		}
		costs = append(costs, amount*p.UnitPrice)
	}
	if len(costs) == 0 {
		return nil
	}
	slices.Sort(costs)
	middle := (costs[(len(costs)-1)/2] + costs[len(costs)/2]) / 2
	return &middle
}

type wasteSum struct {
	Items     int   `json:"items"`
	Value     int64 `json:"value"`
	Estimated bool  `json:"estimated"` // some of the value is
	Unpriced  int   `json:"unpriced"`  // of these nobody knows a price: they aren't in the value
}

func (s *wasteSum) add(value *int64, estimated bool) {
	s.Items++
	if value == nil {
		s.Unpriced++
		return
	}
	s.Value += *value
	s.Estimated = s.Estimated || estimated
}

type periodWaste struct {
	From day `json:"from"`
	To   day `json:"to"`
	wasteSum
}

type productWaste struct {
	Product product `json:"product"`
	wasteSum
}

type waste struct {
	Currency string `json:"currency"`
	// What was thrown away in the period before by the same day, as with spending.
	PreviousSoFar wasteSum       `json:"previous_so_far"`
	Periods       []periodWaste  `json:"periods"`  // the oldest first
	Products      []productWaste `json:"products"` // of the last period, what was thrown away most often first
}

func (s *api) waste(w http.ResponseWriter, r *http.Request, session auth.Session) error {
	at, err := queryPeriods(r)
	if err != nil {
		return err
	}
	zone := r.URL.Query().Get("zone")
	if zone == "" {
		return invalid("zone must be a time zone such as Europe/Bucharest.")
	}
	return s.asMember(w, r, session, func(ctx context.Context, tx db.Tx, m member) (any, error) {
		where, err := findMarket(ctx, tx, m, at.today)
		if err != nil {
			return nil, err
		}
		list, err := rows[thrown](ctx, tx, `
			select (e.occurred_at at time zone $2)::date as "on", e.product_id, p.canonical_name as name,
				(-e.change)::float8 as amount, e.unit::text, e.level_before is not distinct from 'low' as was_low, own.paid::float8
			from public.pantry_event e
			join public.product p on p.id = e.product_id
			left join lateral (
				-- Its last purchase before that. What the lines of its receipt cost together bought all that came in then.
				select sum(l.paid) * private.convert_amount(-e.change, e.unit, b.unit) / b.change as paid
				from public.pantry_event b
				join public.receipt_line l on l.pantry_event_id = b.id and l.kind = 'item'
				join public.receipt r on r.id = l.receipt_id
				where b.pantry_item_id = e.pantry_item_id and b.household_id = $1 and b.reason = 'bought' and b.change > 0
					and r.currency = $5 and private.convert_amount(-e.change, e.unit, b.unit) is not null
				group by b.id
				order by b.occurred_at > e.occurred_at, b.occurred_at desc, b.id limit 1
			) own on true
			where e.household_id = $1 and e.reason = 'thrown_away'
				and e.occurred_at >= $3::date::timestamp at time zone $2 and e.occurred_at < $4::date::timestamp at time zone $2
			order by e.occurred_at desc, e.id`, m.household, zone, at.first, at.end, where.Currency)
		if err != nil {
			return nil, err
		}
		values, err := estimates(ctx, tx, m, where, list, at.first)
		if err != nil {
			return nil, err
		}

		out := waste{Currency: where.Currency, Products: []productWaste{}}
		for _, span := range at.spans() {
			out.Periods = append(out.Periods, periodWaste{From: span.from, To: span.to})
		}
		now := &out.Periods[len(out.Periods)-1]
		for i, t := range list {
			value, estimated := values[i], t.Paid == nil
			for j := range out.Periods {
				if p := &out.Periods[j]; !t.On.Time.Before(p.From.Time) && !t.On.Time.After(p.To.Time) {
					p.add(value, estimated)
				}
			}
			if before := out.Periods[len(out.Periods)-2]; !t.On.Time.Before(before.From.Time) && !t.On.Time.After(at.soFar.Time) {
				out.PreviousSoFar.add(value, estimated)
			}
			if t.On.Time.Before(now.From.Time) {
				continue
			}
			// The household's own "Lapte" and everyone's are one food.
			same := func(p productWaste) bool { return strings.EqualFold(p.Product.Name, t.Name) }
			j := slices.IndexFunc(out.Products, same)
			if j < 0 {
				j = len(out.Products)
				out.Products = append(out.Products, productWaste{Product: product{ID: t.ProductID, Name: t.Name}})
			}
			out.Products[j].add(value, estimated)
		}
		slices.SortFunc(out.Products, func(a, b productWaste) int {
			return cmp.Or(b.Items-a.Items, cmp.Compare(b.Value, a.Value), strings.Compare(a.Product.Name, b.Product.Name))
		})
		out.Products = out.Products[:min(len(out.Products), 20)]
		return out, nil
	})
}

// estimates are the values of all of it: what it had cost, else by prices that somebody paid around then.
func estimates(ctx context.Context, tx db.Tx, m member, where market, list []thrown, first day) ([]*int64, error) {
	values := make([]*int64, len(list))
	var guessed []int
	var items []listed
	for i, t := range list {
		if t.Paid != nil {
			values[i] = new(bani(*t.Paid))
			continue
		}
		guessed = append(guessed, i)
		items = append(items, listed{Name: t.Name, ProductID: t.ProductID, Quantity: t.Amount, Unit: t.Unit})
	}
	if len(items) == 0 {
		return values, nil
	}
	if err := addPieceWeights(ctx, tx, m, items); err != nil {
		return nil, err
	}
	same, alike, err := pricesOf(ctx, tx, m, where, items, first.minus(priceDays))
	if err != nil {
		return nil, err
	}
	for j, i := range guessed {
		t := list[i]
		value := items[j].estimate(same[j], t.On)
		if value == nil {
			value = items[j].estimate(alike[j], t.On)
		}
		if value == nil {
			continue
		}
		if t.Amount == nil && t.WasLow {
			*value *= lowShare
		}
		values[i] = new(bani(*value))
	}
	return values, nil
}
