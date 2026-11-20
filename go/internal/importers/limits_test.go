package importers

import (
	"bytes"
	"runtime"
	"testing"
)

// maxAllocPerInputByte bounds the bytes a parse allocates in total per input
// byte for an input that yields few accounts, which bounds its peak memory
// (spec/otpauth.md "Input limits").
const maxAllocPerInputByte = 40

func allocatedBytes(fn func()) uint64 {
	var before, after runtime.MemStats
	runtime.GC()
	runtime.ReadMemStats(&before)
	fn()
	runtime.ReadMemStats(&after)
	return after.TotalAlloc - before.TotalAlloc
}

// repeatUntil joins copies of unit with sep between prefix and suffix until the
// input reaches size bytes.
func repeatUntil(prefix, unit, sep, suffix string, size int) []byte {
	var b bytes.Buffer
	b.WriteString(prefix)
	for i := 0; b.Len() < size; i++ {
		if i > 0 {
			b.WriteString(sep)
		}
		b.WriteString(unit)
	}
	b.WriteString(suffix)
	return b.Bytes()
}

func TestParseAllocatesInProportionToTheInput(t *testing.T) {
	const size = 2 << 20
	cases := []struct {
		name, prefix, unit, sep, suffix string
		unrecognized                    bool
	}{
		{"array of empty objects", "[", "{}", ",", "]", true},
		{"raivo entries", `[{"kind":"TOTP","secret":"JBSWY3DPEHPK3PXP"},`, "{}", ",", "]", false},
		{"empty 2fas services", `{"services":[`, "{}", ",", "]}", false},
		{"repeated 2fas services key", "{", `"services":[{}]`, ",", "}", false},
		{"2fas groups", `{"services":[{"secret":"JBSWY3DPEHPK3PXP"}],"groups":[`, "0", ",", "]}", false},
		{"aegis group references", `{"db":{"groups":[{"uuid":"g","name":"n"}],"entries":[{"type":"totp","info":{"secret":"JBSWY3DPEHPK3PXP"},"groups":[`, `"g"`, ",", "]}]}}", false},
		{"andotp tags", `[{"type":"TOTP","label":"a","secret":"JBSWY3DPEHPK3PXP","tags":[`, `"t"`, ",", "]}]", false},
		{"bitwarden items", `{"folders":[],"items":[`, "{}", ",", "]}", false},
		{"freeotp+ token order", `{"tokens":[],"tokenOrder":[`, `""`, ",", "]}", false},
		{"freeotp+ secret bytes", `{"tokenOrder":[],"tokens":[{"secret":[`, "0", ",", "]}]}", false},
		{"stratum memberships", `{"Authenticators":[{"Type":2,"Secret":"JBSWY3DPEHPK3PXP"}],"AuthenticatorCategories":[`, "0", ",", "]}", false},
		{"1pux items", `{"accounts":[{"vaults":[{"items":[`, "{}", ",", "]}]}]}", false},
		{"1pux fields", `{"accounts":[{"vaults":[{"items":[{"details":{"sections":[{"fields":[`, "{}", ",", "]}]}}]}]}]}", false},
		{"csv rows", "Title,URL,Username,Password,Notes,OTPAuth\n", "a", "\n", "\n", false},
		{"csv empty rows", "Title,URL,Username,Password,Notes,OTPAuth\n", ",,,,,", "\n", "\n", false},
		{"csv one row of empty fields", "Title,URL,Username,Password,Notes,OTPAuth\n", "", ",", "\n", false},
		{"csv one row of short fields", "Title,URL,Username,Password,Notes,OTPAuth\n", "a", ",", "\n", false},
		{"csv one row of quoted fields", "Title,URL,Username,Password,Notes,OTPAuth\n", `""`, ",", "\n", false},
		{"csv one quoted field of lines", "Title,URL,Username,Password,Notes,OTPAuth\n\"", "a", "\r\n", "\"\n", false},
	}
	for _, tc := range cases {
		t.Run(tc.name, func(t *testing.T) {
			data := repeatUntil(tc.prefix, tc.unit, tc.sep, tc.suffix, size)
			var ok bool
			got := allocatedBytes(func() { _, _, ok, _ = Parse(data) })
			if ok == tc.unrecognized {
				t.Fatalf("recognized = %v", ok)
			}
			if limit := uint64(maxAllocPerInputByte * len(data)); got > limit {
				t.Fatalf("parsing %d bytes allocated %d bytes, over %d", len(data), got, limit)
			}
		})
	}
}
