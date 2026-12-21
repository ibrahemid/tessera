// Package timetest checks how a function's running time grows with its input.
package timetest

import (
	"math"
	"sync"
	"testing"
	"time"
)

const (
	runs  = 7
	bound = 24.0

	ticksPerSample = 10
	minSample      = 5 * time.Millisecond
	tickProbes     = 5
	maxRepGrowth   = 100
)

type clock struct {
	now  func() time.Duration
	once sync.Once
	tick time.Duration
}

var epoch = time.Now()

var monotonic = &clock{now: func() time.Duration { return time.Since(epoch) }}

// Windows advances the monotonic clock only on a timer interrupt, up to 15.6ms apart.
func (c *clock) resolution() time.Duration {
	c.once.Do(func() {
		for range tickProbes {
			start := c.nextReading(c.now())
			c.tick = max(c.tick, c.nextReading(start)-start)
		}
	})
	return c.tick
}

func (c *clock) nextReading(after time.Duration) time.Duration {
	for {
		if t := c.now(); t != after {
			return t
		}
	}
}

func (c *clock) elapsed(fn func(isLarge bool), isLarge bool, reps int) time.Duration {
	start := c.now()
	for range reps {
		fn(isLarge)
	}
	return c.now() - start
}

func (c *clock) repsFor(fn func(isLarge bool), isLarge bool, target time.Duration) int {
	reps := 1
	for {
		took := c.elapsed(fn, isLarge, reps)
		if took >= target {
			return reps
		}
		next := reps * maxRepGrowth
		if took > 0 {
			next = min(next, int(math.Ceil(float64(reps)*1.2*float64(target)/float64(took))))
		}
		reps = max(next, reps+1)
	}
}

// AssertSubquadratic times fn on a small and a large input and fails t when a
// large call takes bound times as long as a small one or longer. Each sample
// repeats fn until it lasts ticksPerSample steps of the clock and at least
// minSample; the fastest call time of runs samples per input counts. With
// large eight times small, a linear cost gives a ratio of about 8 and a
// quadratic one 64.
func AssertSubquadratic(t testing.TB, small, large int, unit string, fn func(isLarge bool)) {
	t.Helper()
	assertSubquadratic(t, monotonic, small, large, unit, fn)
}

func assertSubquadratic(t testing.TB, c *clock, small, large int, unit string, fn func(isLarge bool)) {
	t.Helper()
	ratio, fastestSmall, fastestLarge := growthRatio(c, fn)
	if ratio >= bound {
		t.Errorf("%d %s took %v a call, %d took %v: ratio %.1f, bound %.0f; linear gives about 8, n squared 64",
			large, unit, fastestLarge, small, fastestSmall, ratio, bound)
	}
}

func growthRatio(c *clock, fn func(isLarge bool)) (ratio float64, fastestSmall, fastestLarge time.Duration) {
	target := max(minSample, ticksPerSample*c.resolution())
	var reps [2]int
	for i := range reps {
		reps[i] = c.repsFor(fn, i == 1, target)
	}
	fastest := [2]float64{math.Inf(1), math.Inf(1)}
	for range runs {
		for i := range fastest {
			perCall := float64(c.elapsed(fn, i == 1, reps[i])) / float64(reps[i])
			fastest[i] = min(fastest[i], perCall)
		}
	}
	ratio = fastest[1] / max(fastest[0], math.SmallestNonzeroFloat64)
	return ratio, time.Duration(fastest[0]), time.Duration(fastest[1])
}
