package main

import (
	"errors"
	"fmt"
	"io"
	"os"
	"path/filepath"
	"slices"

	"github.com/ibrahemid/tessera/go/internal/store"
	"github.com/ibrahemid/tessera/go/internal/ui"
	"github.com/ibrahemid/tessera/go/internal/vault"
)

const backupDirEnv = "TESSERA_BACKUP_DIR"

var warnOut io.Writer = os.Stderr

func warn(w io.Writer, msg string) {
	fmt.Fprintln(w, "warning:", ui.Sanitize(msg))
}

// printNote returns a notify function that prints each notice to w.
func printNote(w io.Writer) func(string) {
	return func(msg string) { fmt.Fprintln(w, "note:", ui.Sanitize(msg)) }
}

// versionNotice is the notice for a write that took the stored vault at path
// from format version 1 to 2.
func versionNotice(path string) string {
	return path + " is now format version 2, which Tessera 1.1.0 and earlier (the Mac app and tess) cannot open. " +
		"It returns to version 1 once the Trash is empty (`tess trash empty`) and no account has a note " +
		"(`tess note --clear <account>`) or a manual position (`tess order --clear <account>`)."
}

// vaultWrite names what a vault write did, for the backup record.
type vaultWrite int

const (
	// writeEdit changes the accounts or wraps under the same key.
	writeEdit vaultWrite = iota
	// writeRotate replaces the vault key.
	writeRotate
	// writeReplace puts a new vault file at the path: init or restore.
	writeReplace
	// writeUpgrade persists what an unlock changed; it writes no backup and
	// leaves the record alone.
	writeUpgrade
)

// writeInfo describes a vault write. DEK opens the written envelope and is nil
// when the key is not held, which skips the key test. Rotation is the result
// of testBeforeRotation for writeRotate.
type writeInfo struct {
	Kind     vaultWrite
	DEK      []byte
	Rotation store.KeyTestResult
}

// backupWrite is a vault write that went through: the envelope written at
// Path and the one on disk before it, nil when there was none.
type backupWrite struct {
	Path  string
	Env   *vault.Envelope
	Prior *vault.Envelope
	Info  writeInfo
}

// writeVaultPrior saves env to path and returns the envelope it replaced, nil
// when there was none or it did not parse. When the stored vault was format
// version 1 and env is version 2, it passes versionNotice to notify once the
// save succeeds.
func writeVaultPrior(notify func(string), path string, env *vault.Envelope) (*vault.Envelope, error) {
	prior, err := store.Load(path)
	if err != nil {
		prior = nil
	}
	if err := store.Save(path, env); err != nil {
		return nil, err
	}
	if prior != nil && prior.Version == 1 && env.Version == 2 {
		notify(versionNotice(path))
	}
	return prior, nil
}

// writeVault saves env to path through writeVaultPrior.
func writeVault(notify func(string), path string, env *vault.Envelope) error {
	_, err := writeVaultPrior(notify, path, env)
	return err
}

// saveVault writes the vault, then updates its backup record and writes the
// automatic backup as info describes. Warnings go to w; the version notice
// goes to notify.
func saveVault(w io.Writer, notify func(string), path string, env *vault.Envelope, info writeInfo) (*store.BackupResult, error) {
	prior, err := writeVaultPrior(notify, path, env)
	if err != nil {
		return nil, err
	}
	if info.Kind == writeRotate {
		if err := store.RemoveBackup(path); err != nil {
			warn(w, fmt.Sprintf("%s still opens with the old key and could not be deleted (%s); delete it", store.BackupPath(path), userMessage(err)))
		}
	}
	if info.Kind == writeUpgrade {
		return nil, nil
	}
	return backupAfterWrite(w, backupWrite{Path: path, Env: env, Prior: prior, Info: info}), nil
}

// backupAfterWrite classifies the write in the backup record, then runs the
// backup pass when $TESSERA_BACKUP_DIR is set.
func backupAfterWrite(w io.Writer, b backupWrite) *store.BackupResult {
	dir := os.Getenv(backupDirEnv)
	configured := dir != ""
	current := b.Env.PassphraseWrapFingerprints()
	var prior []string
	if b.Prior != nil {
		prior = b.Prior.PassphraseWrapFingerprints()
	}
	var removed []string
	for _, fp := range prior {
		if !slices.Contains(current, fp) {
			removed = append(removed, fp)
		}
	}
	var errs []error
	_, err := store.UpdateBackupRecord(b.Path, configured, func(r *store.BackupRecord) {
		if b.Prior != nil {
			r.Observe(prior)
		}
		switch b.Info.Kind {
		case writeRotate:
			if b.Info.Rotation != store.KeyNotRun {
				r.KeyTested(b.Info.Rotation)
			}
			r.Retire(removed, current)
		case writeReplace:
			r.Rebaseline(current)
		default:
			if len(removed) > 0 {
				r.Supersede(removed, current)
			}
		}
		r.Observe(current)
	})
	errs = append(errs, err)
	if !configured {
		warnBackup(w, dir, errors.Join(errs...))
		return nil
	}
	res, rec, err := runBackupPass(b.Path, b.Env, b.Info.DEK, dir, true, b.Info.Kind != writeRotate)
	errs = append(errs, err)
	joined := errors.Join(errs...)
	warnBackup(w, dir, joined)
	if rec.NeedsReport() {
		warnUndecided(w, dir, b.Path, rec.UndecidedFiles)
		markUndecidedReported(w, dir, b.Path, joined)
	}
	return res
}

// markUndecidedReported records that the undecided backups were reported. A
// state failure already warned about is not repeated.
func markUndecidedReported(w io.Writer, dir, vaultPath string, warned error) {
	_, err := store.UpdateBackupRecord(vaultPath, true, (*store.BackupRecord).MarkReported)
	var stateErr *store.BackupStateError
	if err != nil && !errors.As(warned, &stateErr) {
		warnBackup(w, dir, err)
	}
}

// runBackupPass runs the key test when configured, allowKeyTest and a held
// key allow it, then the backup pass over dir, and records what the pass did
// when dir is the configured folder. It returns the pass result, the record
// after it and every failure joined.
func runBackupPass(path string, env *vault.Envelope, dek []byte, dir string, configured, allowKeyTest bool) (*store.BackupResult, store.BackupRecord, error) {
	var errs []error
	rec, _ := store.LoadBackupRecord(path)
	if configured && allowKeyTest && dek != nil {
		if wraps := rec.KeyTestWraps(); len(wraps) > 0 {
			if result, ok := keyTest(dir, path, wraps, dek); ok {
				apply := func(r *store.BackupRecord) { r.KeyTested(result) }
				rec = updateRecord(path, rec, apply, &errs)
			}
		}
	}
	res, err := store.WriteBackup(store.BackupRequest{Dir: dir, VaultPath: path, Env: env, At: now(), Record: rec, Configured: configured})
	errs = append(errs, err)
	if configured && res != nil {
		apply := func(r *store.BackupRecord) {
			if res.Written != nil {
				r.Backed(res.Written, res.Digest)
			}
			if res.CleanupCovered != nil {
				r.Cleaned(res.CleanupCovered)
			}
			if res.UndecidedFiles >= 0 {
				r.Counted(res.UndecidedFiles)
			}
		}
		rec = updateRecord(path, rec, apply, &errs)
	}
	return res, rec, errors.Join(errs...)
}

// updateRecord applies fn to the stored record and returns it. When the
// record cannot be written, fn is applied to rec instead, so the rest of the
// pass works from what it found, and the failure is added to errs.
func updateRecord(path string, rec store.BackupRecord, fn func(*store.BackupRecord), errs *[]error) store.BackupRecord {
	updated, err := store.UpdateBackupRecord(path, true, fn)
	if err == nil {
		return updated
	}
	*errs = append(*errs, err)
	fn(&rec)
	return rec
}

// keyTest finds the newest backup in dir carrying one of wraps and reports
// whether dek opens it. It reports false when dir cannot be listed.
func keyTest(dir, vaultPath string, wraps []string, dek []byte) (store.KeyTestResult, bool) {
	file, err := store.KeyTestFile(dir, vaultPath, wraps)
	switch {
	case err != nil:
		return store.KeyNotRun, false
	case file == nil:
		return store.KeyNoFile, true
	case file.PayloadOpensWith(dek):
		return store.KeyOpens, true
	}
	return store.KeyDiffers, true
}

// testBeforeRotation tests the backups carrying wraps the vault lost outside
// tess against the key about to be replaced. prior is the vault as it is on
// disk, oldDEK its key. It reads the record and the folder and writes nothing.
func testBeforeRotation(path string, prior *vault.Envelope, oldDEK []byte) store.KeyTestResult {
	rec, _ := store.LoadBackupRecord(path)
	rec.Observe(prior.PassphraseWrapFingerprints())
	wraps := rec.RotationKeyTestWraps()
	if len(wraps) == 0 {
		return store.KeyNotRun
	}
	dir, err := backupFolder("")
	if err != nil {
		return store.KeyUnreadable
	}
	result, ok := keyTest(dir, path, wraps, oldDEK)
	if !ok {
		return store.KeyUnreadable
	}
	return result
}

// warnBackup prints one warning for each distinct failure joined in err.
func warnBackup(w io.Writer, dir string, err error) {
	seen := map[string]bool{}
	for _, e := range backupFailures(err) {
		msg := backupWarning(dir, e)
		if !seen[msg] {
			seen[msg] = true
			warn(w, msg)
		}
	}
}

// backupFailures returns the failures joined in err.
func backupFailures(err error) []error {
	if err == nil {
		return nil
	}
	joined, ok := err.(interface{ Unwrap() []error })
	if !ok {
		return []error{err}
	}
	var out []error
	for _, e := range joined.Unwrap() {
		out = append(out, backupFailures(e)...)
	}
	return out
}

// isDayWriteFailure reports whether err kept the pass from writing the day
// file.
func isDayWriteFailure(err error) bool {
	var writeErr *store.BackupWriteError
	var dayErr *store.BackupDayFileError
	return errors.Is(err, store.ErrBackupNeedsPassphrase) || errors.As(err, &writeErr) || errors.As(err, &dayErr)
}

// backupWarning is the line for one backup failure in dir.
func backupWarning(dir string, err error) string {
	var dirErr *store.BackupDirError
	var writeErr *store.BackupWriteError
	var dayErr *store.BackupDayFileError
	var notDurable *store.BackupNotDurableError
	var stateErr *store.BackupStateError
	var tooLarge *store.WriteTooLargeError
	switch {
	case errors.As(err, &dirErr):
		return "no backup written: " + backupDirEnvProblem(dirErr)
	case errors.As(err, &tooLarge):
		return fmt.Sprintf("no backup written to %s: %s would be %d bytes, larger than the %d bytes Tessera can open", dir, tooLarge.Path, tooLarge.Size, tooLarge.Limit)
	case errors.Is(err, store.ErrBackupNeedsPassphrase):
		return fmt.Sprintf("no backup written to %s: the vault has no passphrase unlock", dir)
	case errors.As(err, &writeErr):
		return fmt.Sprintf("no backup written to %s: %s; check the folder or change $%s", dir, userMessage(writeErr.Err), backupDirEnv)
	case errors.As(err, &dayErr):
		return dayFileWarning(dayErr)
	case errors.As(err, &notDurable):
		return fmt.Sprintf("the backup %s was written, but %s could not be flushed; it may not survive a power loss", notDurable.Path, notDurable.Dir)
	case errors.As(err, &stateErr):
		return fmt.Sprintf("could not update the backup record %s (%s); check that its folder is writable", stateErr.Path, userMessage(stateErr.Err))
	}
	return userMessage(err)
}

func dayFileWarning(e *store.BackupDayFileError) string {
	switch e.Reason {
	case store.DayFileIsVault:
		return fmt.Sprintf("no backup written: %s is the vault itself; set $%s to another folder", e.Path, backupDirEnv)
	case store.DayFileNotRegular:
		return fmt.Sprintf("no backup written: %s is not a regular file; move or rename it", e.Path)
	case store.DayFileOtherName:
		return fmt.Sprintf("no backup written: %s differs from %s only in letter case; move or rename it", e.Path, filepath.Join(filepath.Dir(e.Path), e.Name))
	case store.DayFileUndecided:
		return fmt.Sprintf("no backup written: %s opens with a key this vault does not use; tess vault backup --delete-old-key deletes it, or move or rename it", e.Path)
	case store.DayFileUnreadable:
		return fmt.Sprintf("no backup written: could not read %s (%v); make it readable, or move or rename it", e.Path, store.ReadFailure(e.Err))
	}
	return fmt.Sprintf("no backup written: %s is a backup of another vault; move or rename it", e.Path)
}

// warnUndecided reports the n backups in dir that open with a key the vault
// at vaultPath does not use.
func warnUndecided(w io.Writer, dir, vaultPath string, n int) {
	verb, them := "open", "them"
	if n == 1 {
		verb, them = "opens", "it"
	}
	warn(w, fmt.Sprintf("%s in %s %s with a key this vault does not use: its key was changed elsewhere, or another vault file was put at %s; tess vault backup --delete-old-key deletes %s, --keep-old-key keeps %s",
		backupCount(n), dir, verb, vaultPath, them, them))
}

func backupDirEnvProblem(e *store.BackupDirError) string {
	switch e.Problem {
	case store.BackupDirRelative:
		return fmt.Sprintf("$%s is a relative path (%s); set it to an absolute path", backupDirEnv, e.Dir)
	case store.BackupDirMissing:
		return fmt.Sprintf("the folder %s in $%s does not exist; create it or change the variable", e.Dir, backupDirEnv)
	case store.BackupDirNotFolder:
		return fmt.Sprintf("%s in $%s is not a folder; set the variable to a folder", e.Dir, backupDirEnv)
	}
	return fmt.Sprintf("cannot open the folder %s in $%s (%v)", e.Dir, backupDirEnv, e.Err)
}
