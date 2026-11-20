package importers

import (
	"archive/zip"
	"bytes"
	"errors"
	"strings"
	"testing"

	"github.com/ibrahemid/tessera/go/internal/account"
)

type capFormat struct {
	name                string
	prefix, sep, suffix string
	entry, bad, broken  string
	zip                 bool
}

const capSecret = "JBSWY3DPEHPK3PXP"

func capFormats() []capFormat {
	onePUX := func(extra string) string {
		return `{"details":{"sections":[{"fields":[{"value":{"totp":"` + extra + `"}}]}]},"overview":{"title":"A"}}`
	}
	return []capFormat{
		{name: "2FAS", prefix: `{"services":[`, sep: ",", suffix: `]}`, broken: `{"name":1}`,
			entry: `{"name":"A","secret":"` + capSecret + `","otp":{"tokenType":"TOTP"}}`,
			bad:   `{"name":"A","secret":"` + capSecret + `","otp":{"tokenType":"NOPE"}}`},
		{name: "Aegis", prefix: `{"version":1,"db":{"version":3,"entries":[`, sep: ",", suffix: `]}}`, broken: `{"name":1}`,
			entry: `{"type":"totp","name":"a","info":{"secret":"` + capSecret + `"}}`,
			bad:   `{"type":"nope","name":"a","info":{"secret":"` + capSecret + `"}}`},
		{name: "andOTP", prefix: `[`, sep: ",", suffix: `]`, broken: `{"issuer":1}`,
			entry: `{"secret":"` + capSecret + `","issuer":"A","label":"a","type":"TOTP"}`,
			bad:   `{"secret":"` + capSecret + `","issuer":"A","label":"a","type":"NOPE"}`},
		{name: "Raivo", prefix: `[`, sep: ",", suffix: `]`, broken: `{"issuer":1}`,
			entry: `{"issuer":"A","secret":"` + capSecret + `","kind":"TOTP"}`,
			bad:   `{"issuer":"A","secret":"` + capSecret + `","kind":"NOPE"}`},
		{name: "Bitwarden", prefix: `{"folders":[],"items":[`, sep: ",", suffix: `]}`, broken: `{"name":1}`,
			entry: `{"name":"A","login":{"totp":"` + capSecret + `"}}`,
			bad:   `{"name":"A","login":{"totp":"otpauth://nope"}}`},
		{name: "Bitwarden Authenticator", prefix: `{"items":[`, sep: ",", suffix: `]}`, broken: `{"name":1}`,
			entry: `{"name":"A","login":{"totp":"` + capSecret + `"}}`,
			bad:   `{"name":"A","login":{"totp":"otpauth://nope"}}`},
		{name: "Proton Authenticator", prefix: `{"version":1,"entries":[`, sep: ",", suffix: `]}`, broken: `{"content":{"name":1}}`,
			entry: `{"content":{"uri":"otpauth://totp/A?secret=` + capSecret + `","entry_type":"Totp","name":"A"}}`,
			bad:   `{"content":{"uri":"otpauth://nope","entry_type":"Totp","name":"A"}}`},
		{name: "FreeOTP+", prefix: `{"tokenOrder":[],"tokens":[`, sep: ",", suffix: `]}`, broken: `{"issuerExt":1}`,
			entry: `{"issuerExt":"A","label":"a","type":"TOTP","algo":"SHA1","secret":[72,101,108,108,111],"digits":6,"period":30}`,
			bad:   `{"issuerExt":"A","label":"a","type":"NOPE","algo":"SHA1","secret":[72,101,108,108,111],"digits":6,"period":30}`},
		{name: "Stratum", prefix: `{"Authenticators":[`, sep: ",", suffix: `]}`, broken: `{"Issuer":1}`,
			entry: `{"Type":2,"Issuer":"A","Secret":"` + capSecret + `","Digits":6,"Period":30}`,
			bad:   `{"Type":9,"Issuer":"A","Secret":"` + capSecret + `","Digits":6,"Period":30}`},
		{name: "1Password", prefix: `{"accounts":[{"vaults":[{"items":[`, sep: ",", suffix: `]}]}]}`, broken: `{"overview":{"title":1}}`,
			entry: onePUX(capSecret), bad: onePUX("otpauth://nope")},
		{name: "1Password archive", prefix: `{"accounts":[{"vaults":[{"items":[`, sep: ",", suffix: `]}]}]}`, broken: `{"overview":{"title":1}}`,
			entry: onePUX(capSecret), bad: onePUX("otpauth://nope"), zip: true},
		{name: "1Password CSV", prefix: "Title,Url,Username,Password,OTPAuth,Favorite,Archived,Tags,Notes\n", sep: "\n", suffix: "\n", broken: `"A`,
			entry: "A,,,," + capSecret, bad: "A,,,,otpauth://nope"},
		{name: "Apple Passwords CSV", prefix: "Title,URL,Username,Password,Notes,OTPAuth\n", sep: "\n", suffix: "\n", broken: `"A`,
			entry: "A,,,,," + capSecret, bad: "A,,,,,otpauth://nope"},
	}
}

func (f capFormat) build(t testing.TB, entries ...string) []byte {
	t.Helper()
	var b strings.Builder
	b.WriteString(f.prefix)
	for i, e := range entries {
		if i > 0 {
			b.WriteString(f.sep)
		}
		b.WriteString(e)
	}
	b.WriteString(f.suffix)
	if !f.zip {
		return []byte(b.String())
	}
	var buf bytes.Buffer
	zw := zip.NewWriter(&buf)
	w, err := zw.Create("export.data")
	if err != nil {
		t.Fatal(err)
	}
	if _, err := w.Write([]byte(b.String())); err != nil {
		t.Fatal(err)
	}
	if err := zw.Close(); err != nil {
		t.Fatal(err)
	}
	return buf.Bytes()
}

func repeated(s string, n int) []string {
	out := make([]string, n)
	for i := range out {
		out[i] = s
	}
	return out
}

func TestParseLimitFailsAtTheFirstAccountPastTheLimit(t *testing.T) {
	const limit = 3
	for _, f := range capFormats() {
		t.Run(f.name, func(t *testing.T) {
			accts, _, ok, err := ParseLimit(f.build(t, repeated(f.entry, limit)...), limit)
			if !ok || err != nil || len(accts) != limit {
				t.Fatalf("at the limit: ok=%v err=%v accounts=%d", ok, err, len(accts))
			}
			accts, _, ok, err = ParseLimit(f.build(t, repeated(f.entry, limit+1)...), limit)
			if !ok || !errors.Is(err, account.ErrTooMany) || accts != nil {
				t.Fatalf("past the limit: ok=%v err=%v accounts=%d", ok, err, len(accts))
			}
			past := append(repeated(f.entry, limit+1), f.bad)
			if _, _, _, err := ParseLimit(f.build(t, past...), limit); !errors.Is(err, account.ErrTooMany) {
				t.Fatalf("an entry error after the cap: err=%v, want the cap", err)
			}
			before := append([]string{f.bad}, repeated(f.entry, limit+1)...)
			if _, _, _, err := ParseLimit(f.build(t, before...), limit); err == nil || errors.Is(err, account.ErrTooMany) {
				t.Fatalf("an entry error before the cap: err=%v, want the entry error", err)
			}
			broken := append(repeated(f.entry, limit+1), f.broken)
			if _, _, _, err := ParseLimit(f.build(t, broken...), limit); err == nil || errors.Is(err, account.ErrTooMany) {
				t.Fatalf("a check error after the cap: err=%v, want the check error", err)
			}
		})
	}
}

func TestParseLimitStopsBuildingAccountsAtTheLimit(t *testing.T) {
	const entries = 5000
	for _, f := range capFormats() {
		t.Run(f.name, func(t *testing.T) {
			data := f.build(t, repeated(f.entry, entries)...)
			var err error
			capped := allocatedBytes(func() { _, _, _, err = ParseLimit(data, 10) })
			if !errors.Is(err, account.ErrTooMany) {
				t.Fatalf("err = %v, want the cap", err)
			}
			whole := allocatedBytes(func() { _, _, _, err = ParseLimit(data, entries) })
			if err != nil {
				t.Fatal(err)
			}
			if capped*4 > whole {
				t.Fatalf("%d entries over a limit of 10 allocated %d bytes, building all of them %d", entries, capped, whole)
			}
		})
	}
}

func TestParseCapsAtMaxPerInput(t *testing.T) {
	f := capFormats()[3]
	accts, _, ok, err := Parse(f.build(t, repeated(f.entry, account.MaxPerInput)...))
	if !ok || err != nil || len(accts) != account.MaxPerInput {
		t.Fatalf("at the cap: ok=%v err=%v accounts=%d", ok, err, len(accts))
	}
	accts, _, ok, err = Parse(f.build(t, repeated(f.entry, account.MaxPerInput+1)...))
	if !ok || !errors.Is(err, account.ErrTooMany) || accts != nil {
		t.Fatalf("past the cap: ok=%v err=%v accounts=%d", ok, err, len(accts))
	}
	if err.Error() != "input has more than 100000 accounts" {
		t.Fatalf("error text %q", err)
	}
}

func TestGroupNamesAreSharedByTheirAccounts(t *testing.T) {
	const services = 200
	name := strings.Repeat("g", 1<<20)
	cases := []struct {
		name, prefix, entry, suffix string
	}{
		{"2FAS", `{"groups":[{"id":"g","name":" ` + name + ` "}],"services":[`,
			`{"name":"A","secret":"` + capSecret + `","otp":{"tokenType":"TOTP"},"groupId":"g"}`, `]}`},
		{"Aegis", `{"version":1,"db":{"version":3,"groups":[{"uuid":"g","name":"` + name + `"}],"entries":[`,
			`{"type":"totp","name":"a","info":{"secret":"` + capSecret + `"},"groups":["g"]}`, `]}}`},
		{"Bitwarden", `{"folders":[{"id":"f","name":"` + name + `"}],"collections":[{"id":"c","name":"` + name + `x"}],"items":[`,
			`{"name":"A","folderId":"f","collectionIds":["c"],"login":{"totp":"` + capSecret + `"}}`, `]}`},
		{"Stratum", `{"Categories":[{"Id":"k","Name":"` + name + `"}],"AuthenticatorCategories":[{"CategoryId":"k","AuthenticatorSecret":"` + capSecret + `"}],"Authenticators":[`,
			`{"Type":2,"Issuer":"A","Secret":"` + capSecret + `","Digits":6,"Period":30}`, `]}`},
		{"1Password", `{"accounts":[{"vaults":[{"attrs":{"name":"` + name + `"},"items":[`,
			`{"details":{"sections":[{"fields":[{"value":{"totp":"` + capSecret + `"}}]}]},"overview":{"title":"A"}}`, `]}]}]}`},
	}
	for _, c := range cases {
		t.Run(c.name, func(t *testing.T) {
			data := []byte(c.prefix + strings.Join(repeated(c.entry, services), ",") + c.suffix)
			var accts []account.Account
			var err error
			got := allocatedBytes(func() { accts, _, _, err = Parse(data) })
			if err != nil || len(accts) != services || accts[services-1].Folder != name {
				t.Fatalf("err=%v accounts=%d", err, len(accts))
			}
			if limit := uint64(maxAllocPerInputByte * len(data)); got > limit {
				t.Fatalf("%d accounts in a group of %d bytes allocated %d bytes, over %d", services, len(name), got, limit)
			}
		})
	}
}

func TestStratumAccountsSharingASecretShareTheirCategories(t *testing.T) {
	const categories, entries = 2000, 2000
	var b strings.Builder
	b.WriteString(`{"Categories":[`)
	for i := range categories {
		if i > 0 {
			b.WriteString(",")
		}
		b.WriteString(`{"Id":"k` + strings.Repeat("x", i%7) + string(rune('a'+i%26)) + itoa(i) + `","Name":"n` + itoa(i) + `"}`)
	}
	b.WriteString(`],"AuthenticatorCategories":[`)
	for i := range categories {
		if i > 0 {
			b.WriteString(",")
		}
		b.WriteString(`{"CategoryId":"k` + strings.Repeat("x", i%7) + string(rune('a'+i%26)) + itoa(i) + `","AuthenticatorSecret":"` + capSecret + `"}`)
	}
	b.WriteString(`],"Authenticators":[`)
	b.WriteString(strings.Join(repeated(`{"Type":2,"Issuer":"A","Secret":"`+capSecret+`","Digits":6,"Period":30}`, entries), ","))
	b.WriteString(`]}`)
	data := []byte(b.String())
	var accts []account.Account
	var err error
	got := allocatedBytes(func() { accts, _, _, err = Parse(data) })
	if err != nil || len(accts) != entries || len(accts[0].Tags) != categories-1 {
		t.Fatalf("err=%v accounts=%d", err, len(accts))
	}
	if limit := uint64(maxAllocPerInputByte * len(data)); got > limit {
		t.Fatalf("%d accounts in %d categories allocated %d bytes, over %d", entries, categories, got, limit)
	}
}

func itoa(i int) string {
	if i == 0 {
		return "0"
	}
	var d []byte
	for ; i > 0; i /= 10 {
		d = append([]byte{byte('0' + i%10)}, d...)
	}
	return string(d)
}
