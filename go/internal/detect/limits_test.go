package detect

import (
	"errors"
	"runtime"
	"strings"
	"testing"
)

// maxAllocPerInputByte bounds the bytes ParseText allocates in total per input
// byte for text that yields few accounts (spec/otpauth.md "Input limits").
const maxAllocPerInputByte = 40

func TestParseTextKeepsTheFirstErrorsAndCountsTheRest(t *testing.T) {
	const link = "otpauth://totp/A?secret=JBSWY3DPEHPK3PXP"
	text := link + "\n" + strings.Repeat("nope\n\n", MaxItemErrors+30) + link + "\n"

	accts, errs, omitted := ParseText(text)
	if len(accts) != 2 {
		t.Fatalf("accounts = %d, want 2", len(accts))
	}
	if len(errs) != MaxItemErrors || omitted != 30 {
		t.Fatalf("kept %d errors and omitted %d, want %d and 30", len(errs), omitted, MaxItemErrors)
	}
	want := redact(Invalid, "nope")
	for i, e := range errs {
		if e.Line != 2+2*i || e.Input != want || !errors.Is(e.Err, errUnrecognizedInput) {
			t.Fatalf("error %d = %+v, want line %d, input %q, unrecognized input", i, e, 2+2*i, want)
		}
	}
}

func TestParseTextAllocatesInProportionToTheInput(t *testing.T) {
	const size = 2 << 20
	cases := []struct{ name, line string }{
		{"short unrecognized lines", "x"},
		{"unrecognized lines", "not an account"},
		{"links without a secret", "otpauth://totp/A?issuer=B"},
		{"links with a bad secret", "otpauth://totp/A?secret=1"},
		{"migration links without a payload", "otpauth-migration://offline?data="},
	}
	for _, tc := range cases {
		t.Run(tc.name, func(t *testing.T) {
			text := strings.Repeat(tc.line+"\n", size/(len(tc.line)+1))
			var errs []ItemError
			var omitted int
			var before, after runtime.MemStats
			runtime.GC()
			runtime.ReadMemStats(&before)
			_, errs, omitted = ParseText(text)
			runtime.ReadMemStats(&after)
			if len(errs) != MaxItemErrors || omitted == 0 {
				t.Fatalf("kept %d errors and omitted %d", len(errs), omitted)
			}
			got, limit := after.TotalAlloc-before.TotalAlloc, uint64(maxAllocPerInputByte*len(text))
			if got > limit {
				t.Fatalf("parsing %d bytes allocated %d bytes, over %d", len(text), got, limit)
			}
		})
	}
}

func TestParseTextSizesItsAccountsByLine(t *testing.T) {
	const n = 20000
	accts, errs, _ := ParseText(strings.TrimSuffix(strings.Repeat("JBSWY3DPEHPK3PXP\n", n), "\n"))
	if len(accts) != n || len(errs) != 0 {
		t.Fatalf("got %d accounts and %d errors, want %d and none", len(accts), len(errs), n)
	}
	if cap(accts) != n {
		t.Fatalf("capacity %d, want %d", cap(accts), n)
	}
}
