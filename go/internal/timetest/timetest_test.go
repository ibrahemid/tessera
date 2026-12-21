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

func coarseClock(tick time.Duration) *clock {
	return &clock{now: func() time.Duration { return time.Since(epoch) / tick * tick }}
}

func TestAssertSubquadratic(t *testing.T) {
	const small, large = 1000, 8000
	clocks := []struct {
		name  string
		clock *clock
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

func TestResolutionFindsTheClockStep(t *testing.T) {
	const tick = 4 * time.Millisecond
	if got := coarseClock(tick).resolution(); got != tick {
		t.Errorf("resolution = %v, want %v", got, tick)
	}
}
