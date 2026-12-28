package auth

import (
	"fmt"
	"net/netip"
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
//   - Per address: how much anyone may ask for at all.
//   - Per account from one address: what stops a single guesser. It uses up less than the account's own limit
//     gives back, so one address can't lock an account for the others.
//   - Per account from everywhere: what stops many addresses guessing together. An address that signed in to
//     this account before isn't held by it, so its owner still gets in at home while that goes on.
type attempts struct {
	address     *limiter
	accountFrom *limiter
	account     *limiter

	mu    sync.Mutex
	known map[string]bool // account and address of a sign-in that worked
}

func newAttempts(now func() time.Time) *attempts {
	return &attempts{
		address:     newLimiter(30, 10*time.Second, now),
		accountFrom: newLimiter(10, 3*time.Minute, now),
		account:     newLimiter(20, 30*time.Second, now),
		known:       map[string]bool{},
	}
}

// someone is the part of an address that one customer of a provider has: all of IPv4, half of IPv6.
func someone(from netip.Addr) string {
	from = from.Unmap().WithZone("")
	if from.Is6() {
		if p, err := from.Prefix(64); err == nil {
			return p.String()
		}
	}
	return from.String()
}

func (a *attempts) fromAddress(from netip.Addr) error {
	if wait, ok := a.address.take(someone(from)); !ok {
		return TooManyAttempts{wait}
	}
	return nil
}

// onAccount counts an attempt before the password is checked, so many at once can't slip through together.
// Call done with how it ended: only a wrong password keeps counting.
func (a *attempts) onAccount(email string, from netip.Addr) (done func(outcome), err error) {
	pair := someone(from) + " " + email
	a.mu.Lock()
	known := a.known[pair]
	a.mu.Unlock()

	if wait, ok := a.accountFrom.take(pair); !ok {
		return nil, TooManyAttempts{wait}
	}
	if !known {
		if wait, ok := a.account.take(email); !ok {
			a.accountFrom.giveBack(pair)
			return nil, TooManyAttempts{wait}
		}
	}
	return func(o outcome) {
		if o == wrongPassword {
			return
		}
		a.accountFrom.giveBack(pair)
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
