// Package detect classifies a payload (an otpauth URI, a Google Authenticator
// migration URI, an app export in JSON, CSV or binary form, or a bare base32
// setup key) and parses it into the canonical account model. It performs no I/O and
// never logs secrets: failures are reported per item with a redacted display
// form. The classification precedence is the interop contract in
// /spec/otpauth.md ("Input detection"); the Swift InputDetect must match.
package detect

import (
	"errors"
	"fmt"
	"strings"
	"unicode"
	"unicode/utf8"

	"github.com/ibrahemid/tessera/go/internal/account"
	"github.com/ibrahemid/tessera/go/internal/base32x"
	"github.com/ibrahemid/tessera/go/internal/importers"
	"github.com/ibrahemid/tessera/go/internal/migration"
	"github.com/ibrahemid/tessera/go/internal/otpauth"
)

// Kind is the classification of a single text payload.
type Kind int

const (
	// Invalid is text no rule recognizes.
	Invalid Kind = iota
	// Migration is an otpauth-migration:// URI (Google Authenticator export).
	Migration
	// OTPAuth is a single otpauth:// URI.
	OTPAuth
	// ExportJSON is an app-export JSON blob (Aegis, 2FAS, Raivo, andOTP,
	// FreeOTP+, Stratum, Bitwarden, Proton Authenticator, Ente Auth, 1PUX).
	ExportJSON
	// SetupKey is a bare base32 secret entered as a setup key.
	SetupKey
	// ExportCSV is an app-export CSV (Apple Passwords, 1Password).
	ExportCSV
	// ExportBinary is a binary app export: a 1Password .1pux archive or an
	// encrypted Stratum backup.
	ExportBinary
)

// String reports the spec-canonical name for a Kind.
func (k Kind) String() string {
	switch k {
	case Migration:
		return "migration"
	case OTPAuth:
		return "otpauth"
	case ExportJSON:
		return "export-json"
	case ExportCSV:
		return "export-csv"
	case ExportBinary:
		return "export-binary"
	case SetupKey:
		return "setup-key"
	default:
		return "invalid"
	}
}

const (
	migrationScheme = "otpauth-migration://"
	maxMagicLen     = 16
)

// runePrefix is the first n runes of s. strings.ToLower maps rune by rune, so
// lowering the prefix decides a scheme check the same as lowering all of s.
func runePrefix(s string, n int) string {
	for i := range s {
		if n == 0 {
			return s[:i]
		}
		n--
	}
	return s
}

// minSetupKeyLen is the minimum length (after stripping spaces and dashes) for a
// token to be treated as a base32 setup key: 16 base32 chars = 10 secret bytes.
const minSetupKeyLen = 16

// Classify returns the Kind of a single text payload by the spec precedence:
// migration URI, otpauth URI, whole-blob app export (JSON, then a registered
// CSV header, then the zip and Stratum binary magics), then the base32
// setup-key guardrail. Anything else is Invalid.
func Classify(text string) Kind {
	t := strings.TrimSpace(text)
	if t == "" {
		return Invalid
	}
	lower := strings.ToLower(runePrefix(t, len(migrationScheme)))
	switch {
	case strings.HasPrefix(lower, migrationScheme):
		return Migration
	case strings.HasPrefix(lower, "otpauth://"):
		return OTPAuth
	}
	switch t[0] {
	case '[', '{':
		return ExportJSON
	}
	firstLine, _, _ := strings.Cut(t, "\n")
	if importers.MatchCSVHeader([]byte(firstLine)) {
		return ExportCSV
	}
	// The binary magics must be checked before the setup-key guardrail: both
	// spellings of the Stratum header are 16 letters that decode as base32.
	magic := []byte(t[:min(len(t), maxMagicLen)])
	if importers.IsZip(magic) || importers.IsStratumEncrypted(magic) {
		return ExportBinary
	}
	if IsLikelyBase32Secret(t) {
		return SetupKey
	}
	return Invalid
}

// IsLikelyBase32Secret reports whether s qualifies as a base32 setup key under
// the spec guardrail: after stripping ASCII spaces and '-', it is a single token
// matching ^[A-Za-z2-7]+$ (case-insensitive), at least 16 chars, that decodes
// cleanly under the lenient base32 rules.
func IsLikelyBase32Secret(s string) bool {
	for _, r := range s {
		switch {
		case r >= 'A' && r <= 'Z', r >= 'a' && r <= 'z', r >= '2' && r <= '7', r == ' ', r == '-':
		default:
			return false
		}
	}
	clean := stripSpacesDashes(s)
	if len(clean) < minSetupKeyLen {
		return false
	}
	for _, r := range clean {
		switch {
		case r >= 'A' && r <= 'Z', r >= 'a' && r <= 'z', r >= '2' && r <= '7':
		default:
			return false
		}
	}
	_, err := base32x.Decode(clean)
	return err == nil
}

func stripAllWhitespace(s string) string {
	var b strings.Builder
	b.Grow(len(s))
	for _, r := range s {
		if unicode.IsSpace(r) {
			continue
		}
		b.WriteRune(r)
	}
	return b.String()
}

func stripSpacesDashes(s string) string {
	var b strings.Builder
	b.Grow(len(s))
	for _, r := range s {
		if r == ' ' || r == '-' {
			continue
		}
		b.WriteRune(r)
	}
	return b.String()
}

// ItemError records one item in a batch that failed to parse. Input is a
// redacted display form, never a full secret: the kind and length for a link
// or anything shaped like a setup key, else the kind and a short prefix.
type ItemError struct {
	Line  int
	Input string
	Err   error
}

func (e ItemError) Error() string {
	if e.Line > 0 {
		return fmt.Sprintf("line %d: %v", e.Line, e.Err)
	}
	return e.Err.Error()
}

// redact returns a safe display form for a payload, so an error can name the
// item without exposing the secret. A link, or unrecognized text holding a link
// or made only of ASCII letters and digits grouped by spaces, tabs, '-' or '=',
// shows its kind and length in characters; anything else shows its kind and
// first four characters.
func redact(kind Kind, raw string) string {
	t := strings.TrimSpace(raw)
	if t == "" {
		return kind.String()
	}
	n := utf8.RuneCountInString(t)
	if kind == Migration || kind == OTPAuth || kind == SetupKey || (kind == Invalid && looksSecret(t)) {
		unit := "characters"
		if n == 1 {
			unit = "character"
		}
		return fmt.Sprintf("%s (%d %s)", kind, n, unit)
	}
	prefix := runePrefix(t, 4)
	var b strings.Builder
	b.WriteString(kind.String())
	b.WriteByte(' ')
	for _, r := range prefix {
		b.WriteRune(r)
	}
	if len(prefix) < len(t) {
		b.WriteString("…")
	}
	return b.String()
}

func looksSecret(t string) bool {
	if strings.Contains(t, "://") {
		return true
	}
	hasAlnum := false
	for i := 0; i < len(t); i++ {
		switch c := t[i]; {
		case c >= 'A' && c <= 'Z', c >= 'a' && c <= 'z', c >= '0' && c <= '9':
			hasAlnum = true
		case c == ' ', c == '\t', c == '-', c == '=':
		default:
			return false
		}
	}
	return hasAlnum
}

// MaxItemErrors is how many per-item errors ParseText keeps, the first ones in
// input order; it counts the rest (spec/otpauth.md "Input limits").
const MaxItemErrors = 100

var (
	errNoInput            = errors.New("no input")
	errUnrecognizedExport = errors.New("unrecognized export")
	errUnrecognizedInput  = errors.New("unrecognized input")
)

// itemErrors keeps the first MaxItemErrors item errors and counts the rest,
// redacting only the ones it keeps.
type itemErrors struct {
	kept    []ItemError
	omitted int
}

func (c *itemErrors) add(line int, kind Kind, input string, err error) {
	if len(c.kept) >= MaxItemErrors {
		c.omitted++
		return
	}
	c.kept = append(c.kept, ItemError{Line: line, Input: redact(kind, input), Err: err})
}

// ParseText classifies and parses a text payload into accounts, collecting a
// per-item error for every line or blob that fails instead of aborting. A blob
// that classifies as a whole-blob export (JSON, CSV or binary) is parsed as one
// export (app exports are legitimately multiline); everything else is split on
// line breaks and each non-empty line is classified independently. errs holds
// the first MaxItemErrors failures in input order and omitted counts the rest.
// A text that yields more than account.MaxPerInput accounts yields none, and
// errs is one account.ErrTooMany at the line of the first account past it.
func ParseText(text string) (accts []account.Account, errs []ItemError, omitted int) {
	return ParseTextLimit(text, account.MaxPerInput)
}

// ParseTextLimit is ParseText for a text that may yield at most limit
// accounts, for a caller that already holds accounts from the same input.
func ParseTextLimit(text string, limit int) (accts []account.Account, errs []ItemError, omitted int) {
	trimmed := strings.TrimSpace(text)
	if trimmed == "" {
		return nil, []ItemError{{Line: 1, Input: "", Err: errNoInput}}, 0
	}
	if k := Classify(trimmed); k == ExportJSON || k == ExportCSV || k == ExportBinary {
		accts, source, ok, err := importers.ParseLimit([]byte(text), limit)
		if ok {
			if err != nil {
				return nil, []ItemError{{Line: 1, Input: redact(k, source), Err: err}}, 0
			}
			return accts, nil, 0
		}
		return nil, []ItemError{{Line: 1, Input: redact(Invalid, trimmed), Err: errUnrecognizedExport}}, 0
	}

	// Wrapped-URI repair (spec § input detection): textareas and mail clients
	// hard-wrap long URIs, so a single URI with embedded line breaks is one
	// URI, not a batch. Applies only when the whole input holds exactly one
	// scheme and the first line alone is a true fragment (fails to parse);
	// a complete first line means the input is a batch.
	if i := strings.IndexAny(trimmed, "\n\r"); i >= 0 {
		if k := Classify(trimmed); (k == OTPAuth || k == Migration) &&
			strings.Count(strings.ToLower(trimmed), "otpauth") == 1 {
			firstLine := strings.TrimSpace(trimmed[:i])
			joined := stripAllWhitespace(trimmed)
			switch k {
			case Migration:
				if _, err := migration.Parse(firstLine); err != nil {
					parsed, err := migration.ParseLimit(joined, limit)
					if err == nil {
						return parsed, nil, 0
					}
					if errors.Is(err, account.ErrTooMany) {
						return nil, tooMany(firstLineNumber(text), k, joined), 0
					}
				}
			case OTPAuth:
				if _, err := otpauth.Parse(firstLine); err != nil {
					if a, err := otpauth.Parse(joined); err == nil {
						if limit < 1 {
							return nil, tooMany(firstLineNumber(text), k, joined), 0
						}
						return []account.Account{a}, nil, 0
					}
				}
			}
		}
	}

	var failed itemErrors
	lineNo, next := 0, 0
	for raw := range strings.SplitSeq(text, "\n") {
		lineNo++
		rest := text[next:]
		next += len(raw) + 1
		line := strings.TrimSpace(raw)
		if line == "" {
			continue
		}
		kind := Classify(line)
		remaining := limit - len(accts)
		switch kind {
		case Migration:
			parsed, err := migration.ParseLimit(line, remaining)
			if errors.Is(err, account.ErrTooMany) {
				return nil, tooMany(lineNo, kind, line), 0
			}
			if err != nil {
				failed.add(lineNo, kind, line, err)
				continue
			}
			accts = appendSized(accts, rest, remaining, parsed...)
		case OTPAuth:
			a, err := otpauth.Parse(line)
			if err != nil {
				failed.add(lineNo, kind, line, err)
				continue
			}
			if remaining < 1 {
				return nil, tooMany(lineNo, kind, line), 0
			}
			accts = appendSized(accts, rest, remaining, a)
		case ExportJSON, ExportCSV, ExportBinary:
			parsed, source, ok, err := importers.ParseLimit([]byte(line), remaining)
			if !ok {
				failed.add(lineNo, Invalid, line, errUnrecognizedExport)
				continue
			}
			if errors.Is(err, account.ErrTooMany) {
				return nil, tooMany(lineNo, kind, source), 0
			}
			if err != nil {
				failed.add(lineNo, kind, source, err)
				continue
			}
			accts = appendSized(accts, rest, remaining, parsed...)
		case SetupKey:
			if remaining < 1 {
				return nil, tooMany(lineNo, kind, line), 0
			}
			accts = appendSized(accts, rest, remaining, setupKeyAccount(line))
		default:
			failed.add(lineNo, Invalid, line, errUnrecognizedInput)
		}
	}
	return accts, failed.kept, failed.omitted
}

// appendSized appends found to accts. The first accounts size the list for
// one account per line of rest, at most limit of them.
func appendSized(accts []account.Account, rest string, limit int, found ...account.Account) []account.Account {
	if accts == nil {
		accts = make([]account.Account, 0, max(len(found), min(strings.Count(rest, "\n")+1, limit)))
	}
	return append(accts, found...)
}

// tooMany is the report of an input that yields more than
// account.MaxPerInput accounts: one error, at the line of the first account
// past the cap.
func tooMany(line int, kind Kind, input string) []ItemError {
	return []ItemError{{Line: line, Input: redact(kind, input), Err: account.ErrTooMany}}
}

// firstLineNumber is the number of the first line of text that holds more
// than white space.
func firstLineNumber(text string) int {
	lead := len(text) - len(strings.TrimLeftFunc(text, unicode.IsSpace))
	return strings.Count(text[:lead], "\n") + 1
}

// setupKeyAccount builds a TOTP account from a bare base32 setup key with the
// spec defaults (SHA1, 6 digits, 30s period, empty issuer and account). The key
// is already validated by IsLikelyBase32Secret via Classify, so the decode
// cannot fail here.
func setupKeyAccount(key string) account.Account {
	secret, _ := base32x.Decode(stripSpacesDashes(key))
	return account.Account{
		Type:      account.TOTP,
		Secret:    secret,
		Algorithm: "SHA1",
		Digits:    6,
		Period:    30,
	}
}
