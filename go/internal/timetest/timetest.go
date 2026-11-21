// Package timetest checks how a function's running time grows with its input.
package timetest

import (
	"math"
	"testing"
	"time"
)

const (
	runs  = 7
	bound = 24.0
)

// AssertSubquadratic runs fn on a small and a large input in turn, runs
// times each, and fails t when the fastest large run takes bound times the
// fastest small one or longer. With large eight times small, a linear cost
// gives a ratio of about 8 and a quadratic one 64.
func AssertSubquadratic(t testing.TB, small, large int, unit string, fn func(isLarge bool)) {
	t.Helper()
	ratio, fastestSmall, fastestLarge := growthRatio(fn)
	if ratio >= bound {
		t.Errorf("%d %s took %v, %d took %v: ratio %.1f, bound %.0f; linear gives about 8, n squared 64",
			large, unit, fastestLarge, small, fastestSmall, ratio, bound)
	}
}

func growthRatio(fn func(isLarge bool)) (ratio float64, fastestSmall, fastestLarge time.Duration) {
	fastest := [2]time.Duration{math.MaxInt64, math.MaxInt64}
	for range runs {
		for i := range fastest {
			start := time.Now()
			fn(i == 1)
			fastest[i] = min(fastest[i], time.Since(start))
		}
	}
	return float64(fastest[1]) / float64(max(fastest[0], 1)), fastest[0], fastest[1]
}
