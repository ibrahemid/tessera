// Package timetest checks how a function's running time grows with its input.
package timetest

import (
	"math"
	"testing"
	"time"
)

const (
	runs      = 7
	bound     = 24.0
	minSample = 5 * time.Millisecond
	minCalls  = 4
)

var epoch = time.Now()

func monotonic() time.Duration { return time.Since(epoch) }

// AssertSubquadratic times fn on a small and a large input and fails t when a
// large call takes bound times as long as a small one or longer. Each sample
// starts when the clock reading changes and calls fn at least minCalls times,
// until the reading has moved minSample or more; the fastest call time of runs
// samples per input counts. With large eight times small, a linear cost gives
// a ratio of about 8 and a quadratic one 64.
func AssertSubquadratic(t testing.TB, small, large int, unit string, fn func(isLarge bool)) {
	t.Helper()
	assertSubquadratic(t, monotonic, small, large, unit, fn)
}

func assertSubquadratic(t testing.TB, now func() time.Duration, small, large int, unit string, fn func(isLarge bool)) {
	t.Helper()
	ratio, fastestSmall, fastestLarge := growthRatio(now, fn)
	if ratio >= bound {
		t.Errorf("%d %s took %v a call, %d took %v: ratio %.1f, bound %.0f; linear gives about 8, n squared 64",
			large, unit, fastestLarge, small, fastestSmall, ratio, bound)
	}
}

func growthRatio(now func() time.Duration, fn func(isLarge bool)) (ratio float64, fastestSmall, fastestLarge time.Duration) {
	fastest := [2]float64{math.Inf(1), math.Inf(1)}
	for range runs {
		for i := range fastest {
			fastest[i] = min(fastest[i], perCall(now, fn, i == 1))
		}
	}
	return fastest[1] / fastest[0], time.Duration(fastest[0]), time.Duration(fastest[1])
}

// Windows moves the monotonic clock only on a timer interrupt, up to 15.6ms apart.
func perCall(now func() time.Duration, fn func(isLarge bool), isLarge bool) float64 {
	start := nextReading(now)
	for calls := 1; ; calls++ {
		fn(isLarge)
		if took := now() - start; calls >= minCalls && took >= minSample {
			return float64(took) / float64(calls)
		}
	}
}

func nextReading(now func() time.Duration) time.Duration {
	first := now()
	for {
		if t := now(); t != first {
			return t
		}
	}
}
