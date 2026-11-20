// Package migration parses Google Authenticator export URIs
// (otpauth-migration://offline?data=...) into the canonical account model.
// The payload is a base64-encoded protobuf (MigrationPayload); it is decoded
// here with low-level wire decoding (no protoc/codegen). Secrets are stored as
// raw key bytes, never base32.
package migration

import (
	"bytes"
	"crypto/rand"
	"encoding/base64"
	"encoding/hex"
	"errors"
	"fmt"
	"net/url"
	"strings"

	"google.golang.org/protobuf/encoding/protowire"

	"github.com/ibrahemid/tessera/go/internal/account"
	"github.com/ibrahemid/tessera/go/internal/otpauth"
)

// MigrationPayload wire field numbers.
const (
	fieldOtpParameters protowire.Number = 1
	fieldVersion       protowire.Number = 2
	fieldBatchSize     protowire.Number = 3
	fieldBatchIndex    protowire.Number = 4
	fieldBatchID       protowire.Number = 5
)

// OtpParameters wire field numbers.
const (
	paramSecret    protowire.Number = 1
	paramName      protowire.Number = 2
	paramIssuer    protowire.Number = 3
	paramAlgorithm protowire.Number = 4
	paramDigits    protowire.Number = 5
	paramType      protowire.Number = 6
	paramCounter   protowire.Number = 7
)

// Algorithm enum values.
const (
	algUnspecified int64 = 0
	algSHA1        int64 = 1
	algSHA256      int64 = 2
	algSHA512      int64 = 3
	algMD5         int64 = 4
)

// DigitCount enum values.
const (
	digitsUnspecified int64 = 0
	digitsSix         int64 = 1
	digitsEight       int64 = 2
)

// OtpType enum values.
const (
	typeUnspecified int64 = 0
	typeHOTP        int64 = 1
	typeTOTP        int64 = 2
)

var errUnexpectedHost = errors.New("migration: unexpected host; the link must start with otpauth-migration://offline?")

type wireError struct {
	text  string
	cause error
}

func (e *wireError) Error() string { return e.text }
func (e *wireError) Unwrap() error { return e.cause }

// protowire's own error text changes between builds, so each failure maps to a fixed text.
var wireErrors = []wireError{
	{"unexpected EOF", wireCause(func() int { _, n := protowire.ConsumeVarint(nil); return n })},
	{"proto: invalid field number", wireCause(func() int { _, _, n := protowire.ConsumeTag([]byte{0}); return n })},
	{"proto: variable length integer overflow", wireCause(func() int {
		_, n := protowire.ConsumeVarint([]byte{0xff, 0xff, 0xff, 0xff, 0xff, 0xff, 0xff, 0xff, 0xff, 0xff})
		return n
	})},
	{"proto: cannot parse reserved wire type", wireCause(func() int { return protowire.ConsumeFieldValue(1, 6, nil) })},
	{"proto: mismatching end group marker", wireCause(func() int {
		return protowire.ConsumeFieldValue(1, protowire.EndGroupType, nil)
	})},
}

const wireParseText = "proto: parse error"

func wireCause(consume func() int) error { return protowire.ParseError(consume()) }

func wireFailure(n int) error {
	err := protowire.ParseError(n)
	for i := range wireErrors {
		if wireErrors[i].cause == err {
			return &wireErrors[i]
		}
	}
	return &wireError{text: wireParseText, cause: err}
}

// Parse decodes an otpauth-migration:// URI into one or more accounts. When the
// export spans multiple QR codes (batch_size > 1), only the parameters present
// in this single URI are returned; the caller merges batches. A payload with
// more than account.MaxPerInput parameters fails with account.ErrTooMany.
func Parse(uri string) ([]account.Account, error) {
	return ParseLimit(uri, account.MaxPerInput)
}

// ParseLimit is Parse for a link that may yield at most limit accounts. The
// whole payload is checked first; its parameters are then converted in order,
// and the first one past limit fails the parse with account.ErrTooMany.
func ParseLimit(uri string, limit int) ([]account.Account, error) {
	u, err := url.Parse(strings.TrimSpace(uri))
	if err != nil {
		// url.Error embeds the URL, and the data parameter is the export
		// payload: every secret in the batch. Report the failure without it.
		return nil, errors.New("migration: invalid URI")
	}
	if u.Scheme != "otpauth-migration" {
		return nil, fmt.Errorf("migration: not an otpauth-migration uri (scheme %s)", otpauth.QuoteValue(u.Scheme))
	}
	if !strings.EqualFold(u.Host, "offline") {
		return nil, errUnexpectedHost
	}

	data, ok := rawQueryValue(u.RawQuery, "data")
	if !ok {
		return nil, fmt.Errorf("migration: missing data query parameter")
	}
	if data == "" {
		return nil, fmt.Errorf("migration: empty data query parameter")
	}

	raw, err := base64.StdEncoding.DecodeString(data)
	if err != nil {
		return nil, fmt.Errorf("migration: base64-decode data: %w", err)
	}

	count := 0
	if err := decodePayload(raw, func(otpParams) error { count++; return nil }); err != nil {
		return nil, err
	}
	if count == 0 {
		return nil, fmt.Errorf("migration: payload contained no otp parameters")
	}

	keep := count <= limit
	var accounts []account.Account
	if keep {
		accounts = make([]account.Account, 0, count)
	}
	converted := 0
	err = decodePayload(raw, func(p otpParams) error {
		a, err := p.toAccount()
		if err != nil {
			return fmt.Errorf("migration: otp parameter %d: %w", converted, err)
		}
		if converted >= limit {
			return account.ErrTooMany
		}
		converted++
		if keep {
			accounts = append(accounts, a)
		}
		return nil
	})
	if err != nil {
		return nil, err
	}
	return accounts, nil
}

// rawQueryValue reads one query parameter without form-decoding it. url.Query
// applies application/x-www-form-urlencoded rules, which turn a literal '+'
// into a space — and '+' is a base64 alphabet character, so a Google export
// containing one would decode to different bytes than it does in the Swift core
// (URLComponents preserves '+'). Percent escapes are still decoded.
func rawQueryValue(rawQuery, name string) (string, bool) {
	for rawQuery != "" {
		var pair string
		pair, rawQuery, _ = strings.Cut(rawQuery, "&")
		if pair == "" {
			continue
		}
		key, value, _ := strings.Cut(pair, "=")
		if key != name {
			continue
		}
		decoded, err := url.PathUnescape(value)
		if err != nil {
			return "", false
		}
		return decoded, true
	}
	return "", false
}

// otpParams holds the decoded fields of one OtpParameters message; secret,
// name and issuer point into the payload.
type otpParams struct {
	secret    []byte
	name      []byte
	issuer    []byte
	algorithm int64
	digits    int64
	otpType   int64
	counter   int64
}

// decodePayload walks the MigrationPayload wire bytes and calls fn with every
// OtpParameters submessage in order. Unknown fields are skipped. Malformed wire
// data is rejected with context; an error from fn ends the walk.
func decodePayload(b []byte, fn func(otpParams) error) error {
	for len(b) > 0 {
		num, typ, n := protowire.ConsumeTag(b)
		if n < 0 {
			return fmt.Errorf("migration: malformed payload tag: %w", wireFailure(n))
		}
		b = b[n:]

		switch num {
		case fieldOtpParameters:
			if typ != protowire.BytesType {
				return fmt.Errorf("migration: otp_parameters has wire type %d, want bytes", typ)
			}
			sub, n := protowire.ConsumeBytes(b)
			if n < 0 {
				return fmt.Errorf("migration: malformed otp_parameters: %w", wireFailure(n))
			}
			b = b[n:]
			p, err := decodeOtpParameters(sub)
			if err != nil {
				return err
			}
			if err := fn(p); err != nil {
				return err
			}
		case fieldVersion, fieldBatchSize, fieldBatchIndex, fieldBatchID:
			if typ != protowire.VarintType {
				return fmt.Errorf("migration: payload field %d has wire type %d, want varint", num, typ)
			}
			_, n := protowire.ConsumeVarint(b)
			if n < 0 {
				return fmt.Errorf("migration: malformed payload field %d: %w", num, wireFailure(n))
			}
			b = b[n:]
		default:
			n := protowire.ConsumeFieldValue(num, typ, b)
			if n < 0 {
				return fmt.Errorf("migration: malformed unknown field %d: %w", num, wireFailure(n))
			}
			b = b[n:]
		}
	}
	return nil
}

// decodeOtpParameters walks one OtpParameters submessage.
func decodeOtpParameters(b []byte) (otpParams, error) {
	var p otpParams
	for len(b) > 0 {
		num, typ, n := protowire.ConsumeTag(b)
		if n < 0 {
			return p, fmt.Errorf("migration: malformed otp parameter tag: %w", wireFailure(n))
		}
		b = b[n:]

		switch num {
		case paramSecret:
			if typ != protowire.BytesType {
				return p, fmt.Errorf("migration: secret has wire type %d, want bytes", typ)
			}
			v, n := protowire.ConsumeBytes(b)
			if n < 0 {
				return p, fmt.Errorf("migration: malformed secret: %w", wireFailure(n))
			}
			b = b[n:]
			p.secret = v
		case paramName:
			if typ != protowire.BytesType {
				return p, fmt.Errorf("migration: name has wire type %d, want bytes", typ)
			}
			v, n := protowire.ConsumeBytes(b)
			if n < 0 {
				return p, fmt.Errorf("migration: malformed name: %w", wireFailure(n))
			}
			b = b[n:]
			p.name = v
		case paramIssuer:
			if typ != protowire.BytesType {
				return p, fmt.Errorf("migration: issuer has wire type %d, want bytes", typ)
			}
			v, n := protowire.ConsumeBytes(b)
			if n < 0 {
				return p, fmt.Errorf("migration: malformed issuer: %w", wireFailure(n))
			}
			b = b[n:]
			p.issuer = v
		case paramAlgorithm:
			if typ != protowire.VarintType {
				return p, fmt.Errorf("migration: algorithm has wire type %d, want varint", typ)
			}
			v, n := protowire.ConsumeVarint(b)
			if n < 0 {
				return p, fmt.Errorf("migration: malformed algorithm: %w", wireFailure(n))
			}
			b = b[n:]
			p.algorithm = int64(v)
		case paramDigits:
			if typ != protowire.VarintType {
				return p, fmt.Errorf("migration: digits has wire type %d, want varint", typ)
			}
			v, n := protowire.ConsumeVarint(b)
			if n < 0 {
				return p, fmt.Errorf("migration: malformed digits: %w", wireFailure(n))
			}
			b = b[n:]
			p.digits = int64(v)
		case paramType:
			if typ != protowire.VarintType {
				return p, fmt.Errorf("migration: type has wire type %d, want varint", typ)
			}
			v, n := protowire.ConsumeVarint(b)
			if n < 0 {
				return p, fmt.Errorf("migration: malformed type: %w", wireFailure(n))
			}
			b = b[n:]
			p.otpType = int64(v)
		case paramCounter:
			if typ != protowire.VarintType {
				return p, fmt.Errorf("migration: counter has wire type %d, want varint", typ)
			}
			v, n := protowire.ConsumeVarint(b)
			if n < 0 {
				return p, fmt.Errorf("migration: malformed counter: %w", wireFailure(n))
			}
			b = b[n:]
			// The wire type is unsigned; a value above int64 range would wrap to
			// a negative counter and be sealed into the vault as one.
			if v > uint64(account.MaxCounter) {
				return p, fmt.Errorf("migration: counter %d exceeds %d", v, account.MaxCounter)
			}
			p.counter = int64(v)
		default:
			n := protowire.ConsumeFieldValue(num, typ, b)
			if n < 0 {
				return p, fmt.Errorf("migration: malformed unknown otp field %d: %w", num, wireFailure(n))
			}
			b = b[n:]
		}
	}
	return p, nil
}

// toAccount maps decoded parameters onto the canonical account model. The
// caller stamps CreatedAt/UpdatedAt; they are left zero here.
func (p otpParams) toAccount() (account.Account, error) {
	if len(p.secret) == 0 {
		return account.Account{}, fmt.Errorf("empty secret")
	}

	a := account.Account{
		Secret:    bytes.Clone(p.secret),
		Algorithm: "SHA1",
		Digits:    6,
		Period:    30,
		Counter:   p.counter,
	}

	id, err := newID()
	if err != nil {
		return account.Account{}, err
	}
	a.ID = id

	// Label name may be "issuer:account"; split on the first ':'.
	if before, after, ok := strings.Cut(string(p.name), ":"); ok {
		a.Issuer = account.CleanText(before)
		a.Account = account.CleanText(after)
	} else {
		a.Account = account.CleanText(string(p.name))
	}
	// The explicit issuer field, when present, is authoritative.
	if iss := account.CleanText(string(p.issuer)); iss != "" {
		a.Issuer = iss
	}

	switch p.algorithm {
	case algUnspecified, algSHA1:
		a.Algorithm = "SHA1"
	case algSHA256:
		a.Algorithm = "SHA256"
	case algSHA512:
		a.Algorithm = "SHA512"
	case algMD5:
		return account.Account{}, fmt.Errorf("algorithm MD5 is not supported by RFC TOTP clients")
	default:
		return account.Account{}, fmt.Errorf("unknown algorithm enum %d", p.algorithm)
	}

	switch p.digits {
	case digitsUnspecified, digitsSix:
		a.Digits = 6
	case digitsEight:
		a.Digits = 8
	default:
		return account.Account{}, fmt.Errorf("unknown digit-count enum %d", p.digits)
	}

	switch p.otpType {
	case typeTOTP, typeUnspecified:
		a.Type = account.TOTP
	case typeHOTP:
		a.Type = account.HOTP
	default:
		return account.Account{}, fmt.Errorf("unknown otp-type enum %d", p.otpType)
	}

	// Steam heuristic: issuer "Steam" is treated as a Steam credential.
	if a.Type == account.TOTP && strings.EqualFold(a.Issuer, "Steam") {
		a.Type = account.Steam
	}

	return a, nil
}

// newID returns a random 32-character hex identifier (16 bytes).
func newID() (string, error) {
	var b [16]byte
	if _, err := rand.Read(b[:]); err != nil {
		return "", fmt.Errorf("migration: generate id: %w", err)
	}
	return hex.EncodeToString(b[:]), nil
}
