package exporters

import (
	"crypto/rand"
	"encoding/base64"
	"encoding/binary"
	"fmt"
	"net/url"

	"google.golang.org/protobuf/encoding/protowire"

	"github.com/ibrahemid/tessera/go/internal/account"
	"github.com/ibrahemid/tessera/go/internal/otpauth"
	"github.com/ibrahemid/tessera/go/internal/qr"
)

// migrationExporter writes Google Authenticator transfer QR codes
// (otpauth-migration://offline?data=...). The payload is the same MigrationPayload
// protobuf the migration package decodes, encoded here with protowire — no
// protoc, no codegen. batchID draws the id every batch of one export shares.
type migrationExporter struct {
	batchID func() (int32, error)
}

// MigrationCode is one transfer QR of a google-migration export: the PNG file
// name and the otpauth-migration URI the image encodes.
type MigrationCode struct {
	Name string
	URI  string
}

func (migrationExporter) Name() string { return "google-migration" }

func (migrationExporter) Description() string {
	return "Google Authenticator transfer QR codes (PNG per batch)"
}

// MultiFile is true: an export is split into batches of at most 10 accounts, so
// a large vault renders many PNGs and a small one renders a single PNG that
// still belongs in a directory alongside its siblings.
func (migrationExporter) MultiFile() bool { return true }

// MigrationPayload wire field numbers, mirroring internal/migration.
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

const (
	// maxAccountsPerBatch and maxPayloadBytes are conservative: Google
	// publishes no per-QR limit, and a QR that is too dense fails to scan on a
	// phone camera long before it fails to decode here. maxPayloadBytes is the
	// budget for the otp_parameters submessages; batchTrailerBytes reserves room
	// for version, batch_size, batch_index and batch_id. If a rendered QR ever
	// fails to decode, LOWER maxPayloadBytes; never raise it.
	maxAccountsPerBatch = 10
	maxPayloadBytes     = 800
	batchTrailerBytes   = 24
	qrPixelSize         = 768
)

// Algorithm, DigitCount and OtpType enum values.
const (
	algSHA1   = 1
	algSHA256 = 2
	algSHA512 = 3

	digitsSix   = 1
	digitsEight = 2

	typeHOTP = 1
	typeTOTP = 2
)

func (e migrationExporter) Render(accts []account.Account) ([]File, []Skipped, error) {
	encoded, skipped := encodeEligible(accts)
	if len(encoded) == 0 {
		return nil, skipped, nil
	}
	batchID, err := e.batchID()
	if err != nil {
		return nil, nil, err
	}
	codes := assembleCodes(encoded, batchID)
	files := make([]File, 0, len(codes))
	for _, c := range codes {
		png, err := qr.EncodePNGBytes(c.URI, qrPixelSize)
		if err != nil {
			return nil, nil, err
		}
		files = append(files, File{Name: c.Name, Data: png})
	}
	return files, skipped, nil
}

// MigrationCodes renders the google-migration export of accts with a given
// batch id: the file name and URI of every QR in order, and the accounts left
// out. It is Render without the random batch id and the PNG encoding, so the
// URIs can be compared byte for byte.
func MigrationCodes(accts []account.Account, batchID int32) ([]MigrationCode, []Skipped) {
	known, unknown := LeaveOutUnknownTypes(accts)
	encoded, skipped := encodeEligible(known)
	return assembleCodes(encoded, batchID), append(skipped, unknown...)
}

// encodeEligible encodes every account the schema can carry, in order, and
// reports the rest.
func encodeEligible(accts []account.Account) (encoded [][]byte, skipped []Skipped) {
	for _, a := range accts {
		params, reason, kind := encodeOtpParameters(a)
		if reason != "" {
			skipped = append(skipped, Skipped{Label: label(a), Reason: reason, Kind: kind})
			continue
		}
		encoded = append(encoded, params)
	}
	return encoded, skipped
}

// assembleCodes splits encoded accounts into batches and builds each batch's
// file name and URI.
func assembleCodes(encoded [][]byte, batchID int32) []MigrationCode {
	if len(encoded) == 0 {
		return nil
	}
	batches := partitionBatches(encoded)
	codes := make([]MigrationCode, 0, len(batches))
	for i, batch := range batches {
		payload := assemblePayload(batch, len(batches), i, batchID)
		codes = append(codes, MigrationCode{
			Name: fmt.Sprintf("google-migration-%d-of-%d.png", i+1, len(batches)),
			URI: "otpauth-migration://offline?data=" +
				url.QueryEscape(base64.StdEncoding.EncodeToString(payload)),
		})
	}
	return codes
}

// encodeOtpParameters renders one account as an OtpParameters submessage. An
// account the schema cannot carry is refused with a reason and its kind rather
// than downgraded: rewriting a period or a digit count would generate wrong
// codes for as long as the account lived in the other app.
func encodeOtpParameters(a account.Account) (params []byte, reason string, kind SkipKind) {
	var typ uint64
	switch a.Type {
	case account.TOTP:
		typ = typeTOTP
	case account.HOTP:
		typ = typeHOTP
	case account.Steam:
		return nil, "Google Authenticator has no Steam entry type", SkipUnsupportedType
	default:
		return nil, (&otpauth.UnknownTypeError{ID: a.ID, Type: a.Type}).Reason(), SkipUnknownType
	}
	var alg uint64
	switch a.Algorithm {
	case "SHA1":
		alg = algSHA1
	case "SHA256":
		alg = algSHA256
	case "SHA512":
		alg = algSHA512
	default:
		return nil, fmt.Sprintf("Google Authenticator does not store the %s algorithm", a.Algorithm), SkipUnsupportedAlgorithm
	}
	var digits uint64
	switch a.Digits {
	case 6:
		digits = digitsSix
	case 8:
		digits = digitsEight
	default:
		return nil, fmt.Sprintf("Google Authenticator stores only 6- and 8-digit codes, this one has %d", a.Digits), SkipUnsupportedDigits
	}
	if a.Type == account.TOTP && a.Period != 30 {
		return nil, fmt.Sprintf("Google Authenticator stores only 30-second codes, this one uses %ds", a.Period), SkipUnsupportedPeriod
	}
	if len(a.Secret) == 0 {
		return nil, "the account has no secret", SkipEmptySecret
	}

	var b []byte
	b = protowire.AppendTag(b, paramSecret, protowire.BytesType)
	b = protowire.AppendBytes(b, a.Secret)
	if name := migrationName(a); name != "" {
		b = protowire.AppendTag(b, paramName, protowire.BytesType)
		b = protowire.AppendString(b, name)
	}
	if a.Issuer != "" {
		b = protowire.AppendTag(b, paramIssuer, protowire.BytesType)
		b = protowire.AppendString(b, a.Issuer)
	}
	b = protowire.AppendTag(b, paramAlgorithm, protowire.VarintType)
	b = protowire.AppendVarint(b, alg)
	b = protowire.AppendTag(b, paramDigits, protowire.VarintType)
	b = protowire.AppendVarint(b, digits)
	b = protowire.AppendTag(b, paramType, protowire.VarintType)
	b = protowire.AppendVarint(b, typ)
	if a.Type == account.HOTP {
		b = protowire.AppendTag(b, paramCounter, protowire.VarintType)
		b = protowire.AppendVarint(b, uint64(a.Counter))
	}
	return b, "", ""
}

// migrationName builds the name field the way Google Authenticator writes it:
// "issuer:account", or the account alone when there is no issuer. A reader
// splits on the first ':' and then lets the explicit issuer field win, so an
// account name that itself contains a ':' and has no issuer is re-read with the
// text before the colon as its issuer.
func migrationName(a account.Account) string {
	if a.Issuer != "" {
		return a.Issuer + ":" + a.Account
	}
	return a.Account
}

// partitionBatches greedily fills batches in vault order under both caps. An
// account whose own encoding exceeds the byte budget still gets a batch of its
// own rather than being dropped.
func partitionBatches(encoded [][]byte) [][][]byte {
	var (
		batches [][][]byte
		current [][]byte
		size    int
	)
	for _, p := range encoded {
		n := protowire.SizeTag(fieldOtpParameters) + protowire.SizeBytes(len(p))
		if len(current) > 0 && (len(current) >= maxAccountsPerBatch || size+n > maxPayloadBytes) {
			batches = append(batches, current)
			current, size = nil, 0
		}
		current = append(current, p)
		size += n
	}
	if len(current) > 0 {
		batches = append(batches, current)
	}
	return batches
}

// assemblePayload writes one MigrationPayload: every otp_parameters submessage
// first, then version, batch_size, batch_index and batch_id.
func assemblePayload(batch [][]byte, batchSize, batchIndex int, batchID int32) []byte {
	b := make([]byte, 0, maxPayloadBytes+batchTrailerBytes)
	for _, p := range batch {
		b = protowire.AppendTag(b, fieldOtpParameters, protowire.BytesType)
		b = protowire.AppendBytes(b, p)
	}
	b = protowire.AppendTag(b, fieldVersion, protowire.VarintType)
	b = protowire.AppendVarint(b, 1)
	b = protowire.AppendTag(b, fieldBatchSize, protowire.VarintType)
	b = protowire.AppendVarint(b, uint64(batchSize))
	b = protowire.AppendTag(b, fieldBatchIndex, protowire.VarintType)
	b = protowire.AppendVarint(b, uint64(batchIndex))
	b = protowire.AppendTag(b, fieldBatchID, protowire.VarintType)
	// batch_id is an int32 in Google's schema and is routinely negative; a
	// negative int32 is written sign-extended to 64 bits.
	b = protowire.AppendVarint(b, uint64(int64(batchID)))
	return b
}

// randomBatchID draws the int32 every batch of one export shares.
func randomBatchID() (int32, error) {
	var buf [4]byte
	if _, err := rand.Read(buf[:]); err != nil {
		return 0, fmt.Errorf("google-migration: generate batch id: %w", err)
	}
	return int32(binary.BigEndian.Uint32(buf[:])), nil
}
