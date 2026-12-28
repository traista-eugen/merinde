package auth

import (
	"context"
	"errors"
	"strings"
	"sync"
	"testing"
	"time"
)

// cheap keeps the tests fast; what it tests doesn't depend on the cost.
var cheap = argon{memoryKiB: 64, passes: 1, keyLen: 32}

func TestHashAndVerify(t *testing.T) {
	hash := cheap.hash("correct horse")
	if !strings.HasPrefix(hash, "$argon2id$v=19$m=64,t=1,p=1$") {
		t.Errorf("unexpected form: %s", hash)
	}
	if hash == cheap.hash("correct horse") {
		t.Error("two hashes of one password are the same: no salt")
	}
	for password, want := range map[string]bool{"correct horse": true, "correct horsf": false, "": false, "Correct horse": false} {
		if got, err := verify(password, hash); got != want || err != nil {
			t.Errorf("verify(%q) = %v, %v", password, got, err)
		}
	}
	// Made with other costs than today's: still good.
	if ok, err := verify("old", (argon{memoryKiB: 128, passes: 2, keyLen: 16}).hash("old")); !ok || err != nil {
		t.Errorf("a hash with other parameters: %v, %v", ok, err)
	}
}

func TestSamePasswordTypedDifferently(t *testing.T) {
	composed, decomposed := "p\u0103r\u0103\u0219i1", "pa\u0306ra\u0306s\u0326i1"
	if ok, _ := verify(decomposed, cheap.hash(composed)); !ok {
		t.Error("ă typed as one character and as two aren't the same password")
	}
}

func TestBrokenHashIsAnErrorAndNeverAMatch(t *testing.T) {
	good := cheap.hash("x")
	for _, hash := range []string{"", "x", "$argon2id$made-up", strings.Replace(good, "argon2id", "argon2i", 1),
		strings.Replace(good, "v=19", "v=16", 1), strings.Replace(good, "t=1", "t=0", 1),
		good[:strings.LastIndex(good, "$")+1]} {
		if ok, err := verify("x", hash); ok || err == nil {
			t.Errorf("verify(%q) = %v, %v", hash, ok, err)
		}
	}
}

func TestNewPassword(t *testing.T) {
	for password, want := range map[string]bool{
		"12345678": true, "1234567": false, "": false, "ăăăăăăăă": true, "ăăăă": false,
		strings.Repeat("a", 1024): true, strings.Repeat("a", 1025): false, "12345678\xff": false,
	} {
		if got := checkNewPassword(password) == nil; got != want {
			t.Errorf("%q: %v, want %v", password, got, want)
		}
	}
}

func TestAQueueThatIsTooLongIsRefusedAtOnce(t *testing.T) {
	p := newPasswords(cheap)
	p.wait = time.Minute
	for range hashesAtOnce {
		if _, err := p.slot(context.Background()); err != nil {
			t.Fatal(err)
		}
	}
	ctx, leave := context.WithCancel(context.Background())
	var waiting sync.WaitGroup
	for range hashesWaiting {
		waiting.Go(func() { p.matches(ctx, "x", nil) })
	}
	for len(p.queue) < cap(p.queue) {
		time.Sleep(time.Millisecond)
	}
	start := time.Now()
	if _, err := p.matches(context.Background(), "x", nil); !errors.Is(err, ErrBusy) || time.Since(start) > 10*time.Second {
		t.Errorf("one too many: %v after %s, want ErrBusy at once", err, time.Since(start))
	}
	leave()
	waiting.Wait()
	if len(p.queue) != hashesAtOnce {
		t.Errorf("%d are still in the queue, want %d", len(p.queue), hashesAtOnce)
	}
}

func TestOnlyAFewHashesAtOnce(t *testing.T) {
	p := newPasswords(cheap)
	p.wait = 20 * time.Millisecond
	for range hashesAtOnce {
		p.slots <- struct{}{}
	}
	if _, err := p.matches(context.Background(), "x", nil); !errors.Is(err, ErrBusy) {
		t.Errorf("with every place taken: %v, want ErrBusy", err)
	}
	ctx, cancel := context.WithCancel(context.Background())
	cancel()
	p.wait = time.Minute
	if _, err := p.hash(ctx, "x"); !errors.Is(err, context.Canceled) {
		t.Errorf("a client that left: %v", err)
	}
	<-p.slots
	if _, err := p.matches(context.Background(), "x", nil); err != nil {
		t.Errorf("with a place free: %v", err)
	}
	if len(p.slots) != hashesAtOnce-1 {
		t.Error("a place wasn't given back")
	}
}

// An unknown account must not answer faster than a wrong password, or the difference tells strangers who has an
// account. The cost is a part of the real one, but still far above everything around it.
func TestUnknownAccountTakesAsLong(t *testing.T) {
	cost := argon{memoryKiB: 8 * 1024, passes: 1, keyLen: 32}
	p := newPasswords(cost)
	hash := cost.hash("right password")
	fastest := func(hash *string) time.Duration {
		best := time.Hour
		for range 5 {
			start := time.Now()
			if ok, err := p.matches(context.Background(), "wrong password", hash); ok || err != nil {
				t.Fatal(ok, err)
			}
			best = min(best, time.Since(start))
		}
		return best
	}
	unknown, wrong := fastest(nil), fastest(&hash)
	t.Logf("unknown %s, wrong %s", unknown, wrong)
	if ratio := float64(unknown) / float64(wrong); ratio < 0.7 || ratio > 1.4 {
		t.Errorf("unknown account %s, wrong password %s", unknown, wrong)
	}
}

func TestLimiter(t *testing.T) {
	now := time.Unix(1_800_000_000, 0)
	l := newLimiter(3, time.Minute, func() time.Time { return now })
	try := func(key string, want bool) {
		t.Helper()
		if _, ok := l.take(key); ok != want {
			t.Errorf("take(%s) = %v, want %v", key, ok, want)
		}
	}
	for range 3 {
		try("a", true)
	}
	try("a", false)
	try("b", true)
	if wait, _ := l.take("a"); wait != time.Minute {
		t.Errorf("wait %s, want 1m", wait)
	}
	now = now.Add(time.Minute) // refused attempts don't make the wait longer
	try("a", true)
	try("a", false)
	l.giveBack("a")
	try("a", true)
	now = now.Add(time.Hour)
	for range 3 {
		try("a", true)
	}
	try("a", false)
}

func TestLimiterMemoryIsBounded(t *testing.T) {
	now := time.Unix(1_800_000_000, 0)
	l := newLimiter(3, time.Minute, func() time.Time { return now })
	l.max = 100
	for i := range 1000 {
		l.take(strings.Repeat("x", i))
	}
	if len(l.fullAt) > 100 {
		t.Errorf("%d keys", len(l.fullAt))
	}
	now = now.Add(time.Hour)
	for i := range 100 {
		l.take(strings.Repeat("y", i+1))
	}
	if len(l.fullAt) > 100 {
		t.Errorf("%d keys", len(l.fullAt))
	}
}

func TestLimiterAtOnce(t *testing.T) {
	l := newLimiter(10, time.Hour, time.Now)
	var wg sync.WaitGroup
	got := make(chan bool, 100)
	for range 100 {
		wg.Go(func() { _, ok := l.take("a"); got <- ok })
	}
	wg.Wait()
	close(got)
	n := 0
	for ok := range got {
		if ok {
			n++
		}
	}
	if n != 10 {
		t.Errorf("%d of 100 got through, want 10", n)
	}
}
