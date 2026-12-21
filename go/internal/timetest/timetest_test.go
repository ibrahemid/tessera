//go:build !race

package timetest

import (
	"testing"
	"time"
)

type recorder struct {
	testing.TB
	failed bool
}

func (r *recorder) Helper() {}

func (r *recorder) Errorf(string, ...any) { r.failed = true }

var sink int

func spin(n int) {
	x := 0
	for i := range n {
		x += i ^ x
	}
	sink = x
}

func coarseClock(tick time.Duration) func() time.Duration {
	return func() time.Duration { return time.Since(epoch) / tick * tick }
}

func TestAssertSubquadratic(t *testing.T) {
	const small, large = 1000, 8000
	clocks := []struct {
		name  string
		clock func() time.Duration
	}{
		{"monotonic", monotonic},
		{"coarse", coarseClock(4 * time.Millisecond)},
	}
	cases := []struct {
		name string
		cost func(n int) int
		fail bool
	}{
		{"linear", func(n int) int { return 1000 * n }, false},
		{"quadratic", func(n int) int { return n * n }, true},
	}
	for _, k := range clocks {
		for _, c := range cases {
			t.Run(k.name+"/"+c.name, func(t *testing.T) {
				r := &recorder{}
				assertSubquadratic(r, k.clock, small, large, "units", func(isLarge bool) {
					n := small
					if isLarge {
						n = large
					}
					spin(c.cost(n))
				})
				if r.failed != c.fail {
					t.Fatalf("failed = %v, want %v", r.failed, c.fail)
				}
			})
		}
	}
}

const (
	readCost   = 50 * time.Nanosecond
	fineStep   = time.Millisecond
	fineFor    = 50 * time.Millisecond
	coarseStep = 15600 * time.Microsecond
)

// virtualClock advances only when read or by simulated work. Its reading
// moves in fine steps at first and in coarse steps after fineFor, as Windows
// does when the timer interrupt rate drops.
type virtualClock struct{ t time.Duration }

func (v *virtualClock) read() time.Duration {
	v.t += readCost
	if v.t < fineFor {
		return v.t / fineStep * fineStep
	}
	return fineFor + (v.t-fineFor)/coarseStep*coarseStep
}

func TestAssertSubquadraticOnAnInterruptClock(t *testing.T) {
	const small, large = 1000, 8000
	cases := []struct {
		name string
		cost func(n int) time.Duration
		fail bool
	}{
		{"linear", func(n int) time.Duration { return time.Duration(n) }, false},
		{"quadratic", func(n int) time.Duration { return time.Duration(n * n / small) }, true},
	}
	for _, c := range cases {
		t.Run(c.name, func(t *testing.T) {
			v := &virtualClock{}
			r := &recorder{}
			assertSubquadratic(r, v.read, small, large, "units", func(isLarge bool) {
				n := small
				if isLarge {
					n = large
				}
				v.t += c.cost(n)
			})
			if r.failed != c.fail {
				t.Fatalf("failed = %v, want %v", r.failed, c.fail)
			}
		})
	}
}
