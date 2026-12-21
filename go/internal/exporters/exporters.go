// Package exporters renders vault accounts into other applications' export
// formats, so a user can leave Tessera the same way they arrived. Rendering is
// pure: an exporter builds files in memory and performs no I/O.
//
// These files are third-party documents, not vault payloads: the canonical-JSON
// rules in /spec/vault-format.md do NOT apply here. JSON is written indented
// with Go's default HTML escaping so the output looks like the app's own export.
// Secrets appear in the rendered files (that is the point of an export) but
// never in an error or a skip label.
package exporters

import (
	"crypto/sha256"
	"encoding/json"
	"errors"
	"fmt"
	"sort"
	"strings"

	"github.com/ibrahemid/tessera/go/internal/account"
	"github.com/ibrahemid/tessera/go/internal/otpauth"
)

// File is one artifact an exporter produces. Name is a base name, never a path.
type File struct {
	Name string
	Data []byte
}

// Skipped names one account, or one field of it, that a format cannot carry,
// with the reason. Label never contains a secret. Kind identifies the reason
// for code; Reason is the text a person reads.
type Skipped struct {
	Label  string
	Reason string
	Kind   SkipKind
}

// SkipKind is the stable identifier of why a format left an account, or one
// field of it, out. It never changes with the reason's wording.
type SkipKind string

const (
	// SkipUnsupportedType: the format has no entry for the account's type.
	SkipUnsupportedType SkipKind = "unsupported_type"
	// SkipUnsupportedAlgorithm: the format cannot store the account's algorithm.
	SkipUnsupportedAlgorithm SkipKind = "unsupported_algorithm"
	// SkipUnsupportedDigits: the format cannot store the account's digit count.
	SkipUnsupportedDigits SkipKind = "unsupported_digits"
	// SkipUnsupportedPeriod: the format cannot store the account's period.
	SkipUnsupportedPeriod SkipKind = "unsupported_period"
	// SkipFormulaName: the account's issuer or account name starts like a
	// spreadsheet formula, so the whole account is left out.
	SkipFormulaName SkipKind = "formula_name"
	// SkipFormulaNote: the account's note starts like a spreadsheet formula, so
	// the account is written without its note.
	SkipFormulaNote SkipKind = "formula_note"
	SkipEmptySecret SkipKind = "empty_secret"
	// SkipUnknownType: the account's type is one this build does not know, so
	// every format, link, QR code and transfer code leaves it out.
	SkipUnknownType SkipKind = "unknown_type"
)

// Exporter renders accounts into one or more files.
type Exporter interface {
	// Name is the --format value: lowercase, hyphenated.
	Name() string
	// Description is one line for `tess export --help`.
	Description() string
	// Render builds the export files. Account order is vault order.
	Render(accts []account.Account) (files []File, skipped []Skipped, err error)
	// MultiFile reports whether this format can render more than one file for
	// a single export. It is a property of the format, not of one run: a
	// format that batches renders a single file for a small vault, so the
	// caller must still write that file into a directory rather than treat
	// the --out path as the file name.
	MultiFile() bool
}

var registry = map[string]Exporter{}

func register(e Exporter) {
	registry[e.Name()] = knownTypesOnly{e}
}

// knownTypesOnly is the guard in front of every registered format: an account
// of a type this build does not know never reaches the format's Render.
type knownTypesOnly struct {
	Exporter
}

func (k knownTypesOnly) Render(accts []account.Account) ([]File, []Skipped, error) {
	known, unknown := LeaveOutUnknownTypes(accts)
	if len(known) == 0 && len(unknown) > 0 {
		return nil, unknown, nil
	}
	files, skipped, err := k.Exporter.Render(known)
	if err != nil {
		return nil, nil, err
	}
	return files, append(skipped, unknown...), nil
}

// LeaveOutUnknownTypes splits accts, keeping vault order, into the accounts
// whose type this build knows and one SkipUnknownType skip for each other one.
func LeaveOutUnknownTypes(accts []account.Account) (known []account.Account, skipped []Skipped) {
	for _, a := range accts {
		var unknown *otpauth.UnknownTypeError
		if errors.As(otpauth.CheckType(a), &unknown) {
			skipped = append(skipped, Skipped{Label: label(a), Reason: unknown.Reason(), Kind: SkipUnknownType})
			continue
		}
		known = append(known, a)
	}
	if skipped == nil {
		return accts, nil
	}
	return known, skipped
}

func init() {
	register(aegisExporter{})
	register(twofasExporter{})
	register(bitwardenExporter{})
	register(protonExporter{})
	register(andOTPExporter{})
	register(appleCSVExporter{})
	register(migrationExporter{batchID: randomBatchID})
}

// Lookup returns the exporter registered under name.
func Lookup(name string) (Exporter, bool) {
	e, ok := registry[strings.ToLower(strings.TrimSpace(name))]
	return e, ok
}

// Names returns every registered format name, sorted.
func Names() []string {
	out := make([]string, 0, len(registry))
	for name := range registry {
		out = append(out, name)
	}
	sort.Strings(out)
	return out
}

// All returns every registered exporter, ordered by name.
func All() []Exporter {
	out := make([]Exporter, 0, len(registry))
	for _, name := range Names() {
		out = append(out, registry[name])
	}
	return out
}

// marshalJSON renders v as indented JSON with a trailing newline, the shape a
// hand-inspected export file has.
func marshalJSON(v any) ([]byte, error) {
	data, err := json.MarshalIndent(v, "", "  ")
	if err != nil {
		return nil, err
	}
	return append(data, '\n'), nil
}

// label names an account for a skip line. It carries no secret.
func label(a account.Account) string {
	switch {
	case a.Issuer != "" && a.Account != "":
		return a.Issuer + " (" + a.Account + ")"
	case a.Issuer != "":
		return a.Issuer
	case a.Account != "":
		return a.Account
	default:
		return "unnamed account"
	}
}

// displayName is the label these formats show in their own list: the issuer
// when there is one, else the account.
func displayName(a account.Account) string {
	if a.Issuer != "" {
		return a.Issuer
	}
	return a.Account
}

// otpauthLabel rebuilds the "issuer:account" label string these formats store
// alongside the URI.
func otpauthLabel(a account.Account) string {
	if a.Issuer != "" {
		return a.Issuer + ":" + a.Account
	}
	return a.Account
}

// exportID derives a stable identifier for the id/uuid field these formats
// carry. It is a hash of the vault id, so re-exporting an unchanged vault
// produces byte-identical files, and it is well formed for any id (test and
// legacy vaults hold ids that are not 32 hex characters). No importer reads it.
func exportID(id string) string { return hashedID("tessera-export-id:" + id) }

// folderID derives the id a format gives a group or folder from the folder
// name, the way exportID derives an entry id, so every entry in one folder
// names the same group and re-exporting is byte-identical.
func folderID(name string) string { return hashedID("tessera-export-folder:" + name) }

// hashedID is the first 16 bytes of SHA-256(s), dashed 8-4-4-4-12.
func hashedID(s string) string {
	sum := sha256.Sum256([]byte(s))
	b := sum[:16]
	return fmt.Sprintf("%x-%x-%x-%x-%x", b[0:4], b[4:6], b[6:8], b[8:10], b[10:16])
}

// exportFolder is one folder as a format's group list carries it, with the
// latest UpdatedAt of its accounts.
type exportFolder struct {
	id            string
	name          string
	lastUpdatedAt int64
}

// foldersOf lists the distinct folders of accts in order of first appearance.
// An account with no folder adds none.
func foldersOf(accts []account.Account) []exportFolder {
	out := []exportFolder{}
	at := map[string]int{}
	for _, a := range accts {
		if a.Folder == "" {
			continue
		}
		i, ok := at[a.Folder]
		if !ok {
			i = len(out)
			at[a.Folder] = i
			out = append(out, exportFolder{id: folderID(a.Folder), name: a.Folder})
		}
		out[i].lastUpdatedAt = max(out[i].lastUpdatedAt, a.UpdatedAt)
	}
	return out
}

// optionalFolderID is the account's folder id, or nil with no folder.
func optionalFolderID(a account.Account) *string {
	if a.Folder == "" {
		return nil
	}
	id := folderID(a.Folder)
	return &id
}

// tokenType renders the account type the way the JSON authenticators spell it.
func tokenType(t account.Type) string {
	return strings.ToUpper(string(t))
}

func intPtr(v int) *int       { return &v }
func int64Ptr(v int64) *int64 { return &v }
func strPtr(v string) *string { return &v }

// optionalStr is nil for an empty string, so a format's null stays null.
func optionalStr(v string) *string {
	if v == "" {
		return nil
	}
	return &v
}
