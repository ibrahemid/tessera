package store

import (
	"crypto/sha256"
	"encoding/hex"
	"slices"

	"github.com/ibrahemid/tessera/go/internal/vault"
)

// BackupRecord is what a surface knows about the passphrase wraps of one
// vault's automatic backups, by wrap fingerprint. See spec/vault-format.md,
// Automatic backups, Wrap record.
type BackupRecord struct {
	BackedUp          []string `json:"backed_up"`
	Superseded        []string `json:"superseded"`
	Retired           []string `json:"retired"`
	Unverified        []string `json:"unverified"`
	Undecided         []string `json:"undecided"`
	CleanupOwed       bool     `json:"cleanup_owed"`
	UndecidedFiles    int      `json:"undecided_files"`
	UndecidedReported bool     `json:"undecided_reported"`
	VaultSHA256       string   `json:"vault_sha256"`
}

// KeyTestResult is the outcome of a key test or a rotation test.
type KeyTestResult int

const (
	KeyNotRun KeyTestResult = iota
	KeyOpens
	KeyDiffers
	KeyNoFile
	KeyUnreadable
)

const (
	backupSupersededCap = 32
	backupRetiredCap    = 32
	backupUnverifiedCap = 64
)

// Observe takes the passphrase wraps the vault carries. Backed-up wraps it no
// longer carries become unverified unless another list already holds them.
func (r *BackupRecord) Observe(current []string) {
	for _, w := range r.BackedUp {
		if slices.Contains(current, w) || slices.Contains(r.Superseded, w) || slices.Contains(r.Retired, w) || slices.Contains(r.Undecided, w) {
			continue
		}
		r.Unverified = addFingerprints(r.Unverified, w)
	}
	r.BackedUp = keepFingerprints(r.BackedUp, current)
	r.dropCurrent(current)
	r.trim()
}

// Retire records the surface's own DEK rotation: the wraps it removed and every
// superseded wrap open with the old key, and their backups are to be deleted.
func (r *BackupRecord) Retire(removed, current []string) {
	before := len(r.Retired)
	for _, w := range slices.Concat(removed, r.Superseded) {
		if !slices.Contains(r.Retired, w) {
			r.Retired = append(r.Retired, w)
		}
	}
	r.Superseded = nil
	r.Unverified = dropFingerprints(r.Unverified, r.Retired)
	r.BackedUp = dropFingerprints(r.BackedUp, removed)
	if len(r.Retired) > before {
		r.CleanupOwed = true
	}
	r.dropCurrent(current)
	r.trim()
}

// Supersede records wraps the surface removed or replaced itself without
// changing the DEK.
func (r *BackupRecord) Supersede(removed, current []string) {
	r.Superseded = addFingerprints(r.Superseded, removed...)
	r.Unverified = dropFingerprints(r.Unverified, removed)
	r.BackedUp = dropFingerprints(r.BackedUp, removed)
	r.dropCurrent(current)
	r.trim()
}

// Rebaseline records that the surface replaced the vault itself.
func (r *BackupRecord) Rebaseline(current []string) {
	r.BackedUp = nil
	r.Superseded = nil
	r.Unverified = nil
	r.VaultSHA256 = ""
	r.dropCurrent(current)
	r.trim()
}

// KeyTestWraps returns the wraps a key test looks for, or nothing when no wrap
// is unverified.
func (r BackupRecord) KeyTestWraps() []string {
	if len(r.Unverified) == 0 {
		return nil
	}
	return r.RotationKeyTestWraps()
}

// RotationKeyTestWraps returns the wraps the test before an own rotation looks
// for.
func (r BackupRecord) RotationKeyTestWraps() []string {
	return addFingerprints(slices.Clone(r.Unverified), r.Superseded...)
}

// KeyTested applies the result of a key test or a rotation test.
func (r *BackupRecord) KeyTested(result KeyTestResult) {
	undecided := len(r.Undecided)
	switch result {
	case KeyNotRun:
		return
	case KeyOpens:
		r.Superseded = addFingerprints(r.Superseded, r.Unverified...)
	case KeyDiffers:
		r.undecide()
	case KeyUnreadable:
		if len(r.Unverified) > 0 {
			r.undecide()
		}
	}
	r.Unverified = nil
	if len(r.Undecided) > undecided {
		r.UndecidedReported = false
	}
	r.trim()
}

func (r *BackupRecord) undecide() {
	r.Undecided = addFingerprints(r.Undecided, slices.Concat(r.Unverified, r.Superseded)...)
	r.Superseded = nil
}

// DeleteUndecided records the person's choice to delete the undecided backups.
func (r *BackupRecord) DeleteUndecided() {
	if len(r.Undecided) > 0 {
		r.Retired = addFingerprints(r.Retired, r.Undecided...)
		r.CleanupOwed = true
	}
	r.clearUndecided()
	r.trim()
}

// KeepUndecided records the person's choice to keep the undecided backups.
func (r *BackupRecord) KeepUndecided() {
	r.clearUndecided()
	r.trim()
}

func (r *BackupRecord) clearUndecided() {
	r.Undecided = nil
	r.UndecidedFiles = 0
	r.UndecidedReported = false
}

// Backed records a day write that carried the written wraps.
func (r *BackupRecord) Backed(written []string, digest string) {
	r.BackedUp = slices.Clone(written)
	r.VaultSHA256 = digest
	r.dropCurrent(written)
	r.trim()
}

// Cleaned records a cleanup pass that deleted every file carrying a covering
// wrap. The cleanup stays owed when a wrap was retired after the pass started.
func (r *BackupRecord) Cleaned(covering []string) {
	if !slices.ContainsFunc(r.Retired, func(w string) bool { return !slices.Contains(covering, w) }) {
		r.CleanupOwed = false
	}
	r.trim()
}

// Counted records the number of undecided backups a pass found.
func (r *BackupRecord) Counted(n int) {
	r.UndecidedFiles = n
	if n == 0 {
		r.Undecided = nil
		r.UndecidedReported = false
	}
	r.trim()
}

// NeedsReport reports whether undecided backups exist that the person was not
// told about.
func (r BackupRecord) NeedsReport() bool {
	return r.UndecidedFiles > 0 && !r.UndecidedReported
}

// MarkReported records that the person was told about the undecided backups.
func (r *BackupRecord) MarkReported() {
	r.UndecidedReported = true
}

// Belongs reports whether a file carrying fileWraps is a backup of the vault
// whose backup content carries current.
func (r BackupRecord) Belongs(fileWraps, current []string) bool {
	return meets(fileWraps, current) || meets(fileWraps, r.Superseded) || meets(fileWraps, r.Retired)
}

// IsUndecided reports whether a file carrying fileWraps waits for the person's
// choice.
func (r BackupRecord) IsUndecided(fileWraps, current []string) bool {
	return !r.Belongs(fileWraps, current) && meets(fileWraps, r.Undecided)
}

// IsCleanupTarget reports whether the cleanup deletes a file carrying
// fileWraps.
func (r BackupRecord) IsCleanupTarget(fileWraps, current []string) bool {
	return meets(fileWraps, r.Retired) && !meets(fileWraps, current)
}

// NeedsBackup reports whether the last backup was of other vault content.
func (r BackupRecord) NeedsBackup(digest string) bool {
	return r.VaultSHA256 != digest
}

// VaultDigest returns the lowercase hex SHA-256 of the envelope's canonical
// encoding, all wraps included.
func VaultDigest(env *vault.Envelope) (string, error) {
	data, err := env.Marshal()
	if err != nil {
		return "", err
	}
	sum := sha256.Sum256(data)
	return hex.EncodeToString(sum[:]), nil
}

func (r *BackupRecord) dropCurrent(current []string) {
	r.Superseded = dropFingerprints(r.Superseded, current)
	r.Retired = dropFingerprints(r.Retired, current)
	r.Unverified = dropFingerprints(r.Unverified, current)
	r.Undecided = dropFingerprints(r.Undecided, current)
}

func (r *BackupRecord) trim() {
	r.Superseded = lastFingerprints(r.Superseded, backupSupersededCap)
	if !r.CleanupOwed {
		r.Retired = lastFingerprints(r.Retired, backupRetiredCap)
	}
	r.Unverified = lastFingerprints(r.Unverified, backupUnverifiedCap)
}

func addFingerprints(list []string, add ...string) []string {
	for _, w := range add {
		if !slices.Contains(list, w) {
			list = append(list, w)
		}
	}
	return list
}

func dropFingerprints(list, drop []string) []string {
	if len(list) == 0 {
		return list
	}
	return slices.DeleteFunc(slices.Clone(list), func(w string) bool { return slices.Contains(drop, w) })
}

func keepFingerprints(list, keep []string) []string {
	if len(list) == 0 {
		return list
	}
	return slices.DeleteFunc(slices.Clone(list), func(w string) bool { return !slices.Contains(keep, w) })
}

func lastFingerprints(list []string, n int) []string {
	if len(list) <= n {
		return list
	}
	return slices.Clone(list[len(list)-n:])
}

func meets(a, b []string) bool {
	return slices.ContainsFunc(a, func(w string) bool { return slices.Contains(b, w) })
}
