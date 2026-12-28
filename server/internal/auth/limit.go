package auth

import (
	"sync"
	"time"
)

// limiter allows a burst of attempts per key and then one more every interval. It remembers per key only the
// moment at which all attempts are back, so a key that did nothing lately takes no memory.
type limiter struct {
	burst int
	every time.Duration
	max   int // keys
	now   func() time.Time

	mu     sync.Mutex
	fullAt map[string]time.Time
}

func newLimiter(burst int, every time.Duration, now func() time.Time) *limiter {
	return &limiter{burst: burst, every: every, max: 20_000, now: now, fullAt: map[string]time.Time{}}
}

// take uses up one attempt, or says how long until there is one.
func (l *limiter) take(key string) (wait time.Duration, ok bool) {
	l.mu.Lock()
	defer l.mu.Unlock()
	now := l.now()
	full, known := l.fullAt[key]
	if full.Before(now) {
		full = now
	}
	full = full.Add(l.every)
	if wait := full.Sub(now) - time.Duration(l.burst)*l.every; wait > 0 {
		return wait, false
	}
	if !known && len(l.fullAt) >= l.max {
		l.makeRoom(now)
	}
	l.fullAt[key] = full
	return 0, true
}

// giveBack undoes one take, for an attempt that turned out not to count.
func (l *limiter) giveBack(key string) {
	l.mu.Lock()
	defer l.mu.Unlock()
	if full, ok := l.fullAt[key]; ok {
		l.fullAt[key] = full.Add(-l.every)
	}
}

// makeRoom drops the keys that have all their attempts back. If a flood of new keys left none of those, some
// others go, so memory stays bounded.
func (l *limiter) makeRoom(now time.Time) {
	for key, full := range l.fullAt {
		if !full.After(now) {
			delete(l.fullAt, key)
		}
	}
	for key := range l.fullAt {
		if len(l.fullAt) <= l.max*9/10 {
			return
		}
		delete(l.fullAt, key)
	}
}
