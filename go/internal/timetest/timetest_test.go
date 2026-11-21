//go:build !race

package timetest

import (
	"testing"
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

func TestAssertSubquadratic(t *testing.T) {
	const small, large = 1000, 8000
	cases := []struct {
		name string
		cost func(n int) int
		fail bool
	}{
		{"linear", func(n int) int { return 1000 * n }, false},
		{"quadratic", func(n int) int { return n * n }, true},
	}
	for _, c := range cases {
		t.Run(c.name, func(t *testing.T) {
			r := &recorder{}
			AssertSubquadratic(r, small, large, "units", func(isLarge bool) {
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
