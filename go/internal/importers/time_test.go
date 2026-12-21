//go:build !race

package importers

import (
	"strings"
	"testing"

	"github.com/ibrahemid/tessera/go/internal/timetest"
)

// growthCount is the small count of a parse-time case; the large one is eight
// times it.
const growthCount = 2000

// sharedCount is the small count of a case whose entries or references share
// a name, high enough for hashing that name once per entry, the cheapest cost
// per entry that grows with it, to outweigh parsing the input.
const sharedCount = 8000

// sharedBytes is how many bytes a shared name grows by per entry or reference:
// 1 MB at sharedCount, 8 MB at eight times it.
const sharedBytes = 128

// fieldBytes is how many bytes each of a 1Password item's title, username,
// note and tags grows by per one-time-password field of that item.
const fieldBytes = 4

// growthName is a group or entry name of n bytes.
func growthName(n int) string {
	return strings.Repeat("Name ", n/5) + "N"
}

// growthSecret is a base32 secret distinct for each i.
func growthSecret(i int) string {
	const alphabet = "ABCDEFGHIJKLMNOPQRSTUVWXYZ234567"
	b := []byte("JBSWY3DP")
	for range 8 {
		b = append(b, alphabet[i%32])
		i /= 32
	}
	return string(b)
}

func joinN(n int, sep string, f func(i int) string) string {
	var b strings.Builder
	for i := range n {
		if i > 0 {
			b.WriteString(sep)
		}
		b.WriteString(f(i))
	}
	return b.String()
}

func alternate(n int, a, b string) string {
	return joinN(n, ",", func(i int) string {
		if i%2 == 0 {
			return `"` + a + `"`
		}
		return `"` + b + `"`
	})
}

type growthCase struct {
	name, unit string
	small      int
	build      func(t *testing.T, n int) (data []byte, accounts int)
}

func groupGrowthCases() []growthCase {
	n2fas := func(group string) string {
		return `{"name":"A","secret":"` + capSecret + `","otp":{"tokenType":"TOTP"},"groupId":"` + group + `"}`
	}
	aegis := func(groups string) string {
		return `{"type":"totp","name":"a","info":{"secret":"` + capSecret + `"},"groups":[` + groups + `],"group":"L"}`
	}
	bitwarden := func(folder, collections string) string {
		return `{"name":"A","folderId":"` + folder + `","collectionIds":[` + collections + `],"login":{"totp":"` + capSecret + `"}}`
	}
	stratum := func(secret string) string {
		return `{"Type":2,"Issuer":"A","Secret":"` + secret + `","Digits":6,"Period":30}`
	}
	member := func(category, secret string) string {
		return `{"CategoryId":"` + category + `","AuthenticatorSecret":"` + secret + `"}`
	}
	onePUX := func(i int) string {
		return `{"details":{"sections":[{"fields":[{"value":{"totp":"` + capSecret + `"}}]}]},"overview":{"title":"T` + itoa(i) + `"}}`
	}
	return []growthCase{
		{"2FAS/groups", "services each in its own group", growthCount, func(t *testing.T, n int) ([]byte, int) {
			return []byte(`{"groups":[` + joinN(n, ",", func(i int) string { return `{"id":"g` + itoa(i) + `","name":"n` + itoa(i) + `"}` }) +
				`],"services":[` + joinN(n, ",", func(i int) string { return n2fas("g" + itoa(i)) }) + `]}`), n
		}},
		{"2FAS/shared", "services in one group named in 128 bytes per service", sharedCount, func(t *testing.T, n int) ([]byte, int) {
			return []byte(`{"groups":[{"id":"g","name":"` + growthName(sharedBytes*n) + `"}],"services":[` +
				joinN(n, ",", func(int) string { return n2fas("g") }) + `]}`), n
		}},
		{"Aegis/groups", "entries each in its own group", growthCount, func(t *testing.T, n int) ([]byte, int) {
			return []byte(`{"version":1,"db":{"version":3,"groups":[` +
				joinN(n, ",", func(i int) string { return `{"uuid":"g` + itoa(i) + `","name":"n` + itoa(i) + `"}` }) +
				`],"entries":[` + joinN(n, ",", func(i int) string { return aegis(`"g` + itoa(i) + `"`) }) + `]}}`), n
		}},
		{"Aegis/shared", "entries in one group named in 128 bytes per entry", sharedCount, func(t *testing.T, n int) ([]byte, int) {
			return []byte(`{"version":1,"db":{"version":3,"groups":[{"uuid":"g","name":"` + growthName(sharedBytes*n) + `"}],"entries":[` +
				joinN(n, ",", func(int) string { return aegis(`"g","g"`) }) + `]}}`), n
		}},
		{"Aegis/references", "references to two groups named in 128 bytes per reference", sharedCount, func(t *testing.T, n int) ([]byte, int) {
			return []byte(`{"version":1,"db":{"version":3,"groups":[{"uuid":"g","name":"` + growthName(sharedBytes*n) + `"},` +
				`{"uuid":"h","name":"` + growthName(sharedBytes*n) + `H"}],"entries":[` + aegis(alternate(n, "g", "h")) + `]}}`), 1
		}},
		{"Bitwarden/groups", "items each in its own folder and collection", growthCount, func(t *testing.T, n int) ([]byte, int) {
			return []byte(`{"folders":[` + joinN(n, ",", func(i int) string { return `{"id":"f` + itoa(i) + `","name":"f` + itoa(i) + `"}` }) +
				`],"collections":[` + joinN(n, ",", func(i int) string { return `{"id":"c` + itoa(i) + `","name":"c` + itoa(i) + `"}` }) +
				`],"items":[` + joinN(n, ",", func(i int) string { return bitwarden("f"+itoa(i), `"c`+itoa(i)+`"`) }) + `]}`), n
		}},
		{"Bitwarden/shared", "items in one folder and two collections named in 128 bytes per item", sharedCount, func(t *testing.T, n int) ([]byte, int) {
			return []byte(`{"folders":[{"id":"f","name":"` + growthName(sharedBytes*n) + `"}],"collections":[{"id":"c","name":"` + growthName(sharedBytes*n) +
				`"},{"id":"d","name":"` + growthName(sharedBytes*n) + `D"}],"items":[` +
				joinN(n, ",", func(int) string { return bitwarden("f", `"c","d","c"`) }) + `]}`), n
		}},
		{"Bitwarden/references", "references to two collections named in 128 bytes per reference", sharedCount, func(t *testing.T, n int) ([]byte, int) {
			return []byte(`{"folders":[{"id":"f","name":"` + growthName(sharedBytes*n) + `"}],"collections":[{"id":"c","name":"` + growthName(sharedBytes*n) +
				`"},{"id":"d","name":"` + growthName(sharedBytes*n) + `D"}],"items":[` + bitwarden("f", alternate(n, "c", "d")) + `]}`), 1
		}},
		{"Stratum/groups", "authenticators each in its own category", growthCount, func(t *testing.T, n int) ([]byte, int) {
			return []byte(`{"Categories":[` + joinN(n, ",", func(i int) string { return `{"Id":"k` + itoa(i) + `","Name":"n` + itoa(i) + `"}` }) +
				`],"AuthenticatorCategories":[` + joinN(n, ",", func(i int) string { return member("k"+itoa(i), growthSecret(i)) }) +
				`],"Authenticators":[` + joinN(n, ",", func(i int) string { return stratum(growthSecret(i)) }) + `]}`), n
		}},
		{"Stratum/shared", "authenticators in one category named in 128 bytes per authenticator", sharedCount, func(t *testing.T, n int) ([]byte, int) {
			return []byte(`{"Categories":[{"Id":"k","Name":"` + growthName(sharedBytes*n) + `"}],"AuthenticatorCategories":[` +
				joinN(n, ",", func(i int) string { return member("k", growthSecret(i)) + "," + member("k", growthSecret(i)) }) +
				`],"Authenticators":[` + joinN(n, ",", func(i int) string { return stratum(growthSecret(i)) }) + `]}`), n
		}},
		{"Stratum/references", "memberships in two categories named in 128 bytes per membership", sharedCount, func(t *testing.T, n int) ([]byte, int) {
			return []byte(`{"Categories":[{"Id":"k","Name":"` + growthName(sharedBytes*n) + `"},{"Id":"l","Name":"` + growthName(sharedBytes*n) + `L"}],` +
				`"AuthenticatorCategories":[` + joinN(n, ",", func(i int) string { return member([]string{"k", "l"}[i%2], capSecret) }) +
				`],"Authenticators":[` + stratum(capSecret) + `]}`), 1
		}},
		{"1Password/shared", "items in one vault named in 128 bytes per item", sharedCount, func(t *testing.T, n int) ([]byte, int) {
			return []byte(`{"accounts":[{"vaults":[{"attrs":{"name":"` + growthName(sharedBytes*n) + `"},"items":[` + joinN(n, ",", onePUX) + `]}]}]}`), n
		}},
		{"1Password/fields", "fields of one item whose title, username, note and tags take 4 bytes per field", growthCount, func(t *testing.T, n int) ([]byte, int) {
			big := growthName(fieldBytes * n)
			return []byte(`{"accounts":[{"vaults":[{"attrs":{"name":"V"},"items":[{"favIndex":1,"details":{"notesPlain":"` + big +
				`","loginFields":[{"value":"` + big + `","designation":"username"}],"sections":[{"fields":[` +
				joinN(n, ",", func(int) string { return `{"value":{"totp":"` + capSecret + `"}}` }) +
				`]}]},"overview":{"title":"` + big + `","tags":["` + big + `","` + big + `T"]}}]}]}]}`), n
		}},
	}
}

// namedEntry is f's entry with its name or title replaced by name.
func namedEntry(f capFormat, name string) string {
	for _, quoted := range []string{`"A"`, `"a"`} {
		if strings.Contains(f.entry, quoted) {
			return strings.Replace(f.entry, quoted, `"`+name+`"`, 1)
		}
	}
	return name + strings.TrimPrefix(f.entry, "A")
}

func growthCases() []growthCase {
	var cases []growthCase
	for _, f := range capFormats() {
		cases = append(cases,
			growthCase{f.name + "/entries", "entries", growthCount, func(t *testing.T, n int) ([]byte, int) {
				return f.build(t, repeated(f.entry, n)...), n
			}},
			growthCase{f.name + "/entry", "bytes in one entry name, in 64ths", growthCount, func(t *testing.T, n int) ([]byte, int) {
				return f.build(t, namedEntry(f, growthName(64*n))), 1
			}},
		)
	}
	return append(cases, groupGrowthCases()...)
}

func TestParseTimeGrowsLinearly(t *testing.T) {
	for _, c := range growthCases() {
		t.Run(c.name, func(t *testing.T) {
			var inputs [2][]byte
			for i, n := range []int{c.small, 8 * c.small} {
				data, want := c.build(t, n)
				accts, _, ok, err := Parse(data)
				if !ok || err != nil || len(accts) != want {
					t.Fatalf("%d %s: ok=%v err=%v accounts=%d, want %d", n, c.unit, ok, err, len(accts), want)
				}
				inputs[i] = data
			}
			timetest.AssertSubquadratic(t, c.small, 8*c.small, c.unit, func(isLarge bool) {
				data := inputs[0]
				if isLarge {
					data = inputs[1]
				}
				_, _, _, _ = Parse(data)
			})
		})
	}
}
