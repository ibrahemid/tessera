//go:build !race

package detect

import (
	"encoding/base64"
	"net/url"
	"strings"
	"testing"

	"google.golang.org/protobuf/encoding/protowire"

	"github.com/ibrahemid/tessera/go/internal/timetest"
)

// growthCount is the small count of every parse-time case; the large one is
// eight times it.
const growthCount = 2000

// namedMigration is a migration link with one parameter named name.
func namedMigration(name string) string {
	var p []byte
	p = protowire.AppendTag(p, 1, protowire.BytesType)
	p = protowire.AppendString(p, "0123456789")
	p = protowire.AppendTag(p, 2, protowire.BytesType)
	p = protowire.AppendString(p, name)
	p = protowire.AppendTag(p, 6, protowire.VarintType)
	p = protowire.AppendVarint(p, 2)
	payload := protowire.AppendTag(nil, 1, protowire.BytesType)
	payload = protowire.AppendBytes(payload, p)
	return "otpauth-migration://offline?data=" + url.QueryEscape(base64.StdEncoding.EncodeToString(payload))
}

func TestParseTextTimeGrowsLinearly(t *testing.T) {
	lines := func(n int, line string) string { return strings.Repeat(line+"\n", n) }
	cases := []struct {
		name, unit string
		build      func(n int) (text string, accounts, errors int)
	}{
		{"links", "link lines", func(n int) (string, int, int) { return lines(n, capURI), n, 0 }},
		{"link", "bytes in one link label, in 64ths", func(n int) (string, int, int) {
			return "otpauth://totp/" + strings.Repeat("Name", 16*n) + "?secret=JBSWY3DPEHPK3PXP", 1, 0
		}},
		{"wrapped link", "bytes in one link wrapped every 64 bytes, in 64ths", func(n int) (string, int, int) {
			link := "otpauth://totp/" + strings.Repeat("Name", 16*n) + "?secret=JBSWY3DPEHPK3PXP"
			var b strings.Builder
			for i := 0; i < len(link); i += 64 {
				b.WriteString(link[i:min(i+64, len(link))] + "\n")
			}
			return b.String(), 1, 0
		}},
		{"setup keys", "setup key lines", func(n int) (string, int, int) { return lines(n, capKey), n, 0 }},
		{"errors", "failing lines", func(n int) (string, int, int) { return lines(n, "otpauth://nope"), 0, MaxItemErrors }},
		{"migration links", "migration lines", func(n int) (string, int, int) { return lines(n, capMigration(1)), n, 0 }},
		{"migration parameters", "parameters in one migration link", func(n int) (string, int, int) {
			return capMigration(n), n, 0
		}},
		{"migration parameter", "bytes in one migration parameter name, in 64ths", func(n int) (string, int, int) {
			return namedMigration(strings.Repeat("Name", 16*n)), 1, 0
		}},
		{"export lines", "Raivo export lines", func(n int) (string, int, int) {
			return capURI + "\n" + lines(n, `[{"issuer":"A","secret":"JBSWY3DPEHPK3PXP","kind":"TOTP"}]`), n + 1, 0
		}},
	}
	for _, c := range cases {
		t.Run(c.name, func(t *testing.T) {
			var inputs [2]string
			for i, n := range []int{growthCount, 8 * growthCount} {
				text, wantAccounts, wantErrors := c.build(n)
				accts, errs, _ := ParseText(text)
				if len(accts) != wantAccounts || len(errs) != wantErrors {
					t.Fatalf("%d %s: accounts=%d errors=%d, want %d and %d", n, c.unit, len(accts), len(errs), wantAccounts, wantErrors)
				}
				inputs[i] = text
			}
			timetest.AssertSubquadratic(t, growthCount, 8*growthCount, c.unit, func(isLarge bool) {
				text := inputs[0]
				if isLarge {
					text = inputs[1]
				}
				_, _, _ = ParseText(text)
			})
		})
	}
}
