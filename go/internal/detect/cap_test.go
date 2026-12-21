package detect

import (
	"encoding/base64"
	"errors"
	"net/url"
	"runtime"
	"strings"
	"testing"

	"google.golang.org/protobuf/encoding/protowire"

	"github.com/ibrahemid/tessera/go/internal/account"
)

const (
	capURI = "otpauth://totp/A?secret=JBSWY3DPEHPK3PXP"
	capKey = "ZB573K4APD63E6RLD3WAHI3QFZ35RLEP"
)

func capMigration(params int) string {
	var p []byte
	p = protowire.AppendTag(p, 1, protowire.BytesType)
	p = protowire.AppendString(p, "0123456789")
	p = protowire.AppendTag(p, 6, protowire.VarintType)
	p = protowire.AppendVarint(p, 2)
	var payload []byte
	for range params {
		payload = protowire.AppendTag(payload, 1, protowire.BytesType)
		payload = protowire.AppendBytes(payload, p)
	}
	return "otpauth-migration://offline?data=" + url.QueryEscape(base64.StdEncoding.EncodeToString(payload))
}

func wantTooMany(t *testing.T, accts []account.Account, errs []ItemError, omitted, line int) {
	t.Helper()
	if accts != nil || omitted != 0 || len(errs) != 1 || !errors.Is(errs[0].Err, account.ErrTooMany) || errs[0].Line != line {
		t.Fatalf("accounts=%d omitted=%d errs=%v, want the cap at line %d", len(accts), omitted, errs, line)
	}
}

func TestParseTextLimitCountsAccountsAcrossLines(t *testing.T) {
	const limit = 3
	cases := []struct {
		name string
		text string
		line int
	}{
		{"links", strings.Repeat(capURI+"\n", 4), 4},
		{"setup keys", strings.Repeat(capKey+"\n", 4), 4},
		{"migration line", capURI + "\n" + capKey + "\n" + capMigration(2), 3},
		{"export line", capURI + "\n" + `[{"issuer":"A","secret":"JBSWY3DPEHPK3PXP","kind":"TOTP"},{"issuer":"B","secret":"JBSWY3DPEHPK3PXP","kind":"TOTP"},{"issuer":"C","secret":"JBSWY3DPEHPK3PXP","kind":"TOTP"}]`, 2},
		{"errors before the cap", "junk\n" + strings.Repeat(capURI+"\n", 3) + "otpauth://nope\n" + capKey + "\njunk", 6},
	}
	for _, c := range cases {
		t.Run(c.name, func(t *testing.T) {
			accts, errs, omitted := ParseTextLimit(c.text, limit)
			wantTooMany(t, accts, errs, omitted, c.line)
		})
	}
	accts, errs, _ := ParseTextLimit(strings.Repeat(capURI+"\n", 3)+"junk", limit)
	if len(accts) != limit || len(errs) != 1 || errors.Is(errs[0].Err, account.ErrTooMany) {
		t.Fatalf("at the limit: accounts=%d errs=%v", len(accts), errs)
	}
}

func TestParseTextLimitCapsAWholeInput(t *testing.T) {
	export := `[{"issuer":"A","secret":"JBSWY3DPEHPK3PXP","kind":"TOTP"},` + "\n" +
		`{"issuer":"B","secret":"JBSWY3DPEHPK3PXP","kind":"TOTP"}]`
	accts, errs, omitted := ParseTextLimit(export, 1)
	wantTooMany(t, accts, errs, omitted, 1)
	if errs[0].Input != redact(ExportJSON, "Raivo") {
		t.Fatalf("input %q", errs[0].Input)
	}

	link := capMigration(3)
	wrapped := "\n\n" + link[:30] + "\n" + link[30:]
	accts, errs, omitted = ParseTextLimit(wrapped, 2)
	wantTooMany(t, accts, errs, omitted, 3)
	if accts, errs, _ := ParseTextLimit(wrapped, 3); len(accts) != 3 || errs != nil {
		t.Fatalf("wrapped link at the limit: accounts=%d errs=%v", len(accts), errs)
	}

	wrappedURI := "otpauth://totp/A?\nsecret=JBSWY3DPEHPK3PXP"
	accts, errs, omitted = ParseTextLimit(wrappedURI, 0)
	wantTooMany(t, accts, errs, omitted, 1)
}

func TestParseTextCapsAtMaxPerInput(t *testing.T) {
	accts, errs, _ := ParseText(strings.Repeat(capKey+"\n", account.MaxPerInput))
	if len(accts) != account.MaxPerInput || errs != nil {
		t.Fatalf("at the cap: accounts=%d errs=%v", len(accts), errs)
	}
	accts, errs, omitted := ParseText(strings.Repeat(capKey+"\n", account.MaxPerInput+1))
	wantTooMany(t, accts, errs, omitted, account.MaxPerInput+1)
	if errs[0].Err.Error() != "input has more than 100000 accounts" {
		t.Fatalf("error text %q", errs[0].Err)
	}
}

func TestLinesPastTheCapAreNotParsed(t *testing.T) {
	small := strings.Repeat(capURI+"\n", 2*account.MaxPerInput)
	large := strings.Repeat(capURI+"\n", 4*account.MaxPerInput)
	alloc := func(text string) int64 {
		var before, after runtime.MemStats
		runtime.GC()
		runtime.ReadMemStats(&before)
		accts, errs, omitted := ParseText(text)
		runtime.ReadMemStats(&after)
		wantTooMany(t, accts, errs, omitted, account.MaxPerInput+1)
		return int64(after.TotalAlloc - before.TotalAlloc)
	}
	smallAlloc, largeAlloc := alloc(small), alloc(large)
	if grew, budget := largeAlloc-smallAlloc, int64(2*(len(large)-len(small))); grew > budget {
		t.Fatalf("%d more input bytes past the cap allocated %d more bytes, over %d", len(large)-len(small), grew, budget)
	}
}
