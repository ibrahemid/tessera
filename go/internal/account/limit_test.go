package account

import (
	"strconv"
	"testing"
)

func TestErrTooManyNamesMaxPerInput(t *testing.T) {
	want := "input has more than " + strconv.Itoa(MaxPerInput) + " accounts"
	if got := ErrTooMany.Error(); got != want {
		t.Fatalf("ErrTooMany = %q, want %q", got, want)
	}
}
