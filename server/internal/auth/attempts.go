package auth

import (
	"fmt"
	"net/netip"
	"slices"
	"sync"
	"time"
)

// TooManyAttempts says how long to wait.
type TooManyAttempts struct{ Wait time.Duration }

func (e TooManyAttempts) Error() string {
	return fmt.Sprintf("auth: too many attempts, wait %s", e.Wait)
}

// attempts limits guessing. It lives in memory: there is one program, and a restart forgives.
//
//   - Per network: how much anyone may ask for at all.
//   - Per account from one network: what stops a single guesser. Even the widest network uses up only a tenth
//     of what the account's own limit gives back, so it takes ten of them to keep an account locked.
//   - Per account from everywhere: what stops many networks guessing together. Where the owner signed in before,
//     or has a session, it doesn't hold, and neither do the wider networks of the limit above, which neighbours
//     share. So they still get in at home while that goes on.
type attempts struct {
	network     perNetwork
	accountFrom perNetwork
	account     *limiter

	mu    sync.Mutex
	known map[string]bool // account and address of a sign-in that worked
}

func newAttempts(now func() time.Time) *attempts {
	return &attempts{
		network: perNetwork{
			newLimiter(30, 10*time.Second, now),
			newLimiter(60, 5*time.Second, now),
			newLimiter(120, 2500*time.Millisecond, now),
		},
		accountFrom: perNetwork{
			newLimiter(10, 6*time.Minute, now),
			newLimiter(12, 5*time.Minute+30*time.Second, now),
			newLimiter(15, 5*time.Minute, now),
		},
		account: newLimiter(40, 30*time.Second, now),
		known:   map[string]bool{},
	}
}

// networks are the parts of an address that one customer of a provider may have, the smallest first. For IPv4
// that is the address. For IPv6 it is a /64, but often a /56 at home and up to a /48 for a server.
func networks(from netip.Addr) []string {
	from = from.Unmap().WithZone("")
	if !from.Is6() {
		return []string{from.String()}
	}
	var all []string
	for _, bits := range []int{64, 56, 48} {
		p, _ := from.Prefix(bits) // fails only for more bits than there are
		all = append(all, p.String())
	}
	return all
}

// place is where an account is known: the smallest network.
func place(from netip.Addr) string { return networks(from)[0] }

// perNetwork has a limiter for each of the networks.
type perNetwork [3]*limiter

// take uses up one attempt in every network of the address, or in none. The widest comes first, so that someone
// with very many small ones doesn't fill the memory with them.
func (p perNetwork) take(from netip.Addr, account string) (giveBack func(), err error) {
	return p.takeIn(networks(from), account)
}

func (p perNetwork) takeIn(networks []string, account string) (giveBack func(), err error) {
	keys := slices.Clone(networks)
	for i := range keys {
		keys[i] += " " + account
	}
	first := len(keys)
	giveBack = func() {
		for i := first; i < len(keys); i++ {
			p[i].giveBack(keys[i])
		}
	}
	for first > 0 {
		if wait, ok := p[first-1].take(keys[first-1]); !ok {
			giveBack()
			return nil, TooManyAttempts{wait}
		}
		first--
	}
	return giveBack, nil
}

func (a *attempts) fromAddress(from netip.Addr) error {
	_, err := a.network.take(from, "")
	return err
}

// onAccount counts an attempt before the password is checked, so many at once can't slip through together.
// hasSession: the account is signed in from this address. Call done with how it ended: only a wrong password
// keeps counting.
func (a *attempts) onAccount(email string, from netip.Addr, hasSession bool) (done func(outcome), err error) {
	pair := place(from) + " " + email
	a.mu.Lock()
	known := hasSession || a.known[pair]
	a.mu.Unlock()

	in := networks(from)
	if known {
		in = in[:1]
	}
	giveBack, err := a.accountFrom.takeIn(in, email)
	if err != nil {
		return nil, err
	}
	if !known {
		if wait, ok := a.account.take(email); !ok {
			giveBack()
			return nil, TooManyAttempts{wait}
		}
	}
	return func(o outcome) {
		if o == wrongPassword {
			return
		}
		giveBack()
		if !known {
			a.account.giveBack(email)
		}
		if o == signedIn {
			a.mu.Lock()
			defer a.mu.Unlock()
			if len(a.known) >= 10_000 {
				clear(a.known)
			}
			a.known[pair] = true
		}
	}, nil
}

type outcome int

const (
	wrongPassword outcome = iota
	signedIn
	notChecked // the server failed, or the client left
)
