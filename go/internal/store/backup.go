package store

import (
	"errors"
	"fmt"
	"io"
	"io/fs"
	"os"
	"path/filepath"
	"regexp"
	"sort"
	"strings"
	"time"

	"github.com/ibrahemid/tessera/go/internal/vault"
)

// BackupRetention is how many dated backup files a backup folder keeps.
const BackupRetention = 30

const backupDateLayout = "20060102"

var backupNamePattern = regexp.MustCompile(`^tessera-backup-[0-9]{8}\.json$`)

var (
	readBackupFile = readBackupEnvelope
	syncBackupDir  = syncDir
)

// ErrBackupNeedsPassphrase reports a vault with no passphrase wrap, which is
// never written to a backup folder.
var ErrBackupNeedsPassphrase = errors.New("store: the vault has no passphrase unlock; only a vault that opens with a passphrase is backed up")

// BackupDirProblem says why a backup folder cannot be used.
type BackupDirProblem int

const (
	BackupDirRelative BackupDirProblem = iota + 1
	BackupDirMissing
	BackupDirNotFolder
	BackupDirUnreadable
)

// BackupDirError reports a backup folder that cannot be used.
type BackupDirError struct {
	Dir     string
	Problem BackupDirProblem
	Err     error
}

func (e *BackupDirError) Error() string {
	switch e.Problem {
	case BackupDirRelative:
		return fmt.Sprintf("store: the backup folder %s is a relative path; use an absolute path", e.Dir)
	case BackupDirMissing:
		return fmt.Sprintf("store: the backup folder %s does not exist; create it or choose another folder", e.Dir)
	case BackupDirNotFolder:
		return fmt.Sprintf("store: the backup folder %s is not a folder; choose a folder", e.Dir)
	}
	return fmt.Sprintf("store: cannot open the backup folder %s: %v", e.Dir, e.Err)
}

func (e *BackupDirError) Unwrap() error { return e.Err }

// BackupPruneError reports older backup files that could not be deleted after
// a backup was written.
type BackupPruneError struct {
	Paths []string
	Err   error
}

func (e *BackupPruneError) Error() string {
	if len(e.Paths) == 1 {
		return fmt.Sprintf("store: could not delete the older backup %s (%v); delete it by hand", e.Paths[0], e.Err)
	}
	return fmt.Sprintf("store: could not delete the older backups %s (%v); delete them by hand", strings.Join(e.Paths, ", "), e.Err)
}

func (e *BackupPruneError) Unwrap() error { return e.Err }

// DayFileReason says why a backup pass did not replace the file at the day
// file name.
type DayFileReason int

const (
	DayFileIsVault DayFileReason = iota + 1
	DayFileNotRegular
	DayFileOtherName
	DayFileNotThisVault
	DayFileUndecided
	DayFileUnreadable
)

// BackupDayFileError reports a file at the day file name that a backup pass
// left as it was. Path is the file found; Name is the day file name; Err is
// the read failure when Reason is DayFileUnreadable.
type BackupDayFileError struct {
	Path   string
	Name   string
	Reason DayFileReason
	Err    error
}

func (e *BackupDayFileError) Error() string {
	switch e.Reason {
	case DayFileIsVault:
		return fmt.Sprintf("store: %s is the vault itself; choose another backup folder", e.Path)
	case DayFileNotRegular:
		return fmt.Sprintf("store: %s is not a regular file; move or rename it", e.Path)
	case DayFileOtherName:
		return fmt.Sprintf("store: %s differs from %s only in letter case; move or rename it", e.Path, e.Name)
	case DayFileUndecided:
		return fmt.Sprintf("store: %s opens with a key this vault does not use; move or rename it", e.Path)
	case DayFileUnreadable:
		return fmt.Sprintf("store: could not read %s (%v); make it readable, or move or rename it", e.Path, ReadFailure(e.Err))
	}
	return fmt.Sprintf("store: %s is a backup of another vault; move or rename it", e.Path)
}

func (e *BackupDayFileError) Unwrap() error { return e.Err }

// ReadFailure is the cause of a failed file read without the path it names.
func ReadFailure(err error) error {
	var pathErr *fs.PathError
	if errors.As(err, &pathErr) {
		return pathErr.Err
	}
	return err
}

// BackupWriteError reports a day file that could not be checked or written.
type BackupWriteError struct {
	Path string
	Err  error
}

func (e *BackupWriteError) Error() string {
	return fmt.Sprintf("store: could not write the backup %s: %v", e.Path, e.Err)
}

func (e *BackupWriteError) Unwrap() error { return e.Err }

// BackupCleanupError reports a cleanup pass that left backups opening with a
// retired wrap. Paths are the files not deleted; Unread are the backup files
// that could not be opened or read to check them; Err is the folder listing
// error.
type BackupCleanupError struct {
	Dir    string
	Paths  []string
	Unread []string
	Err    error
}

func (e *BackupCleanupError) Error() string {
	if e.Err != nil {
		return fmt.Sprintf("store: could not read %s to delete backups that open with a passphrase this vault no longer uses (%v); check the folder", e.Dir, e.Err)
	}
	var parts []string
	switch len(e.Paths) {
	case 0:
	case 1:
		parts = append(parts, fmt.Sprintf("could not delete 1 backup in %s that opens with a passphrase this vault no longer uses: %s; delete it, or tess tries again at the next change", e.Dir, e.Paths[0]))
	default:
		parts = append(parts, fmt.Sprintf("could not delete %d backups in %s that open with a passphrase this vault no longer uses: %s; delete them, or tess tries again at the next change", len(e.Paths), e.Dir, strings.Join(e.Paths, ", ")))
	}
	switch len(e.Unread) {
	case 0:
	case 1:
		parts = append(parts, fmt.Sprintf("could not read 1 backup in %s to check whether it opens with a passphrase this vault no longer uses: %s; make it readable or delete it, or tess tries again at the next change", e.Dir, e.Unread[0]))
	default:
		parts = append(parts, fmt.Sprintf("could not read %d backups in %s to check whether they open with a passphrase this vault no longer uses: %s; make them readable or delete them, or tess tries again at the next change", len(e.Unread), e.Dir, strings.Join(e.Unread, ", ")))
	}
	return "store: " + strings.Join(parts, ". ")
}

func (e *BackupCleanupError) Unwrap() error { return e.Err }

// BackupNotDurableError reports a day file renamed into place while its folder
// could not be flushed.
type BackupNotDurableError struct {
	Path string
	Dir  string
	Err  error
}

func (e *BackupNotDurableError) Error() string {
	return fmt.Sprintf("store: the backup %s was written, but %s could not be flushed (%v); it may not survive a power loss", e.Path, e.Dir, e.Err)
}

func (e *BackupNotDurableError) Unwrap() error { return e.Err }

type notRegularError struct {
	path string
}

func (e *notRegularError) Error() string {
	return fmt.Sprintf("store: %s is not a regular file", e.path)
}

// isUnreadable reports a backup read that failed in the file system, as
// opposed to a file that is gone, is not a regular file, is over the size
// limit or is not a vault.
func isUnreadable(err error) bool {
	var pathErr *fs.PathError
	var notRegular *notRegularError
	return errors.As(err, &pathErr) && !errors.Is(err, fs.ErrNotExist) && !errors.As(err, &notRegular)
}

type unlinkOutcome int

const (
	unlinkRemoved unlinkOutcome = iota
	unlinkAbsent
	unlinkChanged
	unlinkFailed
)

// removeIfUnchanged deletes path only while the name still refers to the
// regular file read describes: the same device and inode, size and
// modification time.
func removeIfUnchanged(path string, read os.FileInfo) (unlinkOutcome, error) {
	now, err := os.Lstat(path)
	switch {
	case errors.Is(err, fs.ErrNotExist):
		return unlinkAbsent, nil
	case err != nil:
		return unlinkFailed, err
	case !now.Mode().IsRegular() || !os.SameFile(now, read) || now.Size() != read.Size() || !now.ModTime().Equal(read.ModTime()):
		return unlinkChanged, nil
	}
	if err := removeFile(path); err != nil {
		if errors.Is(err, fs.ErrNotExist) {
			return unlinkAbsent, nil
		}
		return unlinkFailed, err
	}
	return unlinkRemoved, nil
}

// BackupRequest describes one backup pass over Dir for the vault at VaultPath.
// Record is the vault's backup record after classification and the key test;
// Configured is set when Dir is the folder in $TESSERA_BACKUP_DIR.
type BackupRequest struct {
	Dir        string
	VaultPath  string
	Env        *vault.Envelope
	At         time.Time
	Record     BackupRecord
	Configured bool
}

// BackupResult describes what a backup pass wrote, deleted and counted.
// CleanupCovered is the snapshot's retired list when the cleanup pass in the
// configured folder succeeded, nil otherwise. UndecidedFiles is -1 when the
// pass did not count. RemovedRetired holds the Removed files that carry a
// retired wrap and no wrap of the backup content.
type BackupResult struct {
	Path           string
	Removed        []string
	RemovedRetired []string
	Cleaned        []string
	NotDurable     bool
	Written        []string
	Digest         string
	CleanupCovered []string
	UndecidedFiles int
}

// CheckBackupDir returns a *BackupDirError when dir is not an absolute path to
// an existing folder.
func CheckBackupDir(dir string) error {
	if !filepath.IsAbs(dir) {
		return &BackupDirError{Dir: dir, Problem: BackupDirRelative}
	}
	info, err := os.Stat(dir)
	switch {
	case errors.Is(err, fs.ErrNotExist):
		return &BackupDirError{Dir: dir, Problem: BackupDirMissing, Err: err}
	case err != nil:
		return &BackupDirError{Dir: dir, Problem: BackupDirUnreadable, Err: err}
	case !info.IsDir():
		return &BackupDirError{Dir: dir, Problem: BackupDirNotFolder}
	}
	return nil
}

// BackupName is the backup file name for the UTC day of t.
func BackupName(t time.Time) string {
	return "tessera-backup-" + t.UTC().Format(backupDateLayout) + ".json"
}

// BackupDate returns the day a backup file name carries.
func BackupDate(name string) (time.Time, bool) {
	if !backupNamePattern.MatchString(name) {
		return time.Time{}, false
	}
	d, err := time.Parse(backupDateLayout, strings.TrimSuffix(strings.TrimPrefix(name, "tessera-backup-"), ".json"))
	return d, err == nil
}

// HasPassphraseWrap reports whether env carries a passphrase wrap.
func HasPassphraseWrap(env *vault.Envelope) bool {
	for _, w := range env.Wraps {
		if w.Type == "passphrase" {
			return true
		}
	}
	return false
}

// ListBackups returns the names of the backup files in dir, newest first.
func ListBackups(dir string) ([]string, error) {
	entries, err := os.ReadDir(dir)
	if err != nil {
		return nil, err
	}
	return backupNames(entries), nil
}

func backupNames(entries []os.DirEntry) []string {
	var names []string
	for _, e := range entries {
		if !e.IsDir() && backupNamePattern.MatchString(e.Name()) {
			names = append(names, e.Name())
		}
	}
	sort.Sort(sort.Reverse(sort.StringSlice(names)))
	return names
}

// WriteBackup runs a backup pass: it writes Env, keeping only its passphrase
// wraps, to the day file for At in Dir when that name is free or holds a
// backup of this vault; keeps the BackupRetention newest dated files and
// deletes older ones that are backups of this vault; deletes the backups that
// open only with a retired wrap when the record owes a cleanup; and counts the
// backups waiting for the person's choice. The vault file is never written or
// deleted. Errors come back joined; the result is nil only when the folder
// check failed.
func WriteBackup(req BackupRequest) (*BackupResult, error) {
	return runBackup(req, true)
}

// CleanBackups runs the cleanup and the count of a backup pass without writing
// a day file or applying retention.
func CleanBackups(req BackupRequest) (*BackupResult, error) {
	return runBackup(req, false)
}

// KeyTestFile returns the newest backup in dir, other than the vault file,
// whose passphrase wraps meet wraps. It returns nil and no error when none
// does or wraps is empty, and the error when dir cannot be listed.
func KeyTestFile(dir, vaultPath string, wraps []string) (*vault.Envelope, error) {
	if len(wraps) == 0 {
		return nil, nil
	}
	names, err := ListBackups(dir)
	if err != nil {
		return nil, fmt.Errorf("store: list the backups in %s: %w", dir, err)
	}
	vaultInfo := statVault(vaultPath)
	for _, name := range names {
		env, info, err := readBackupFile(filepath.Join(dir, name))
		if err != nil || isSameFile(info, vaultInfo) {
			continue
		}
		if meets(env.PassphraseWrapFingerprints(), wraps) {
			return env, nil
		}
	}
	return nil, nil
}

type backupRead struct {
	env   *vault.Envelope
	info  os.FileInfo
	wraps []string
	err   error
}

type backupPass struct {
	req       BackupRequest
	current   []string
	vaultInfo os.FileInfo
	reads     map[string]backupRead
	gone      map[string]bool
	res       *BackupResult
	errs      []error
}

func runBackup(req BackupRequest, write bool) (*BackupResult, error) {
	if err := CheckBackupDir(req.Dir); err != nil {
		return nil, err
	}
	digest, err := VaultDigest(req.Env)
	if err != nil {
		return nil, err
	}
	p := &backupPass{
		req:       req,
		current:   req.Env.PassphraseWrapFingerprints(),
		vaultInfo: statVault(req.VaultPath),
		reads:     map[string]backupRead{},
		gone:      map[string]bool{},
		res:       &BackupResult{Digest: digest, UndecidedFiles: -1},
	}
	var day []byte
	if write {
		if day = p.dayFileData(); day != nil {
			removeStaleBackupTemps(req.Dir, time.Now())
		}
	}
	entries, listErr := os.ReadDir(req.Dir)
	names := backupNames(entries)
	if day != nil && p.writeDayFile(day, entries, listErr) {
		if listErr != nil {
			p.errs = append(p.errs, fmt.Errorf("store: could not read %s to delete older backups: %w", req.Dir, listErr))
		} else {
			p.retain(names)
		}
	}
	if req.Configured && req.Record.CleanupOwed {
		p.clean(names, listErr)
	}
	if req.Configured && len(req.Record.Undecided) > 0 && listErr == nil {
		p.count(names)
	}
	return p.res, errors.Join(p.errs...)
}

func (p *backupPass) read(name string) backupRead {
	if r, ok := p.reads[name]; ok {
		return r
	}
	env, info, err := readBackupFile(filepath.Join(p.req.Dir, name))
	r := backupRead{env: env, info: info, err: err}
	if err == nil {
		r.wraps = env.PassphraseWrapFingerprints()
	}
	p.reads[name] = r
	return r
}

// dayFileData encodes the day file: the vault keeping only its passphrase
// wraps. It records why there is none and returns nil when there is nothing to
// write or the file would be over the size limit.
func (p *backupPass) dayFileData() []byte {
	if !HasPassphraseWrap(p.req.Env) {
		p.errs = append(p.errs, ErrBackupNeedsPassphrase)
		return nil
	}
	stripped := *p.req.Env
	stripped.Wraps = p.req.Env.Wraps[:0:0]
	for _, w := range p.req.Env.Wraps {
		if w.Type == "passphrase" {
			stripped.Wraps = append(stripped.Wraps, w)
		}
	}
	path := filepath.Join(p.req.Dir, BackupName(p.req.At))
	data, err := stripped.Marshal()
	if err == nil {
		err = checkSize(path, data)
	}
	if err != nil {
		p.errs = append(p.errs, &BackupWriteError{Path: path, Err: err})
		return nil
	}
	return data
}

func (p *backupPass) writeDayFile(data []byte, entries []os.DirEntry, listErr error) bool {
	name := BackupName(p.req.At)
	path := filepath.Join(p.req.Dir, name)
	for attempt := 0; ; attempt++ {
		if attempt > 0 {
			delete(p.reads, name)
			entries, listErr = os.ReadDir(p.req.Dir)
		}
		exists, err := p.checkDayFile(name, entries, listErr)
		if err != nil {
			p.errs = append(p.errs, err)
			return false
		}
		err = writeAtomicFlush(path, data, exists, backupTempPrefix, syncBackupDir)
		var taken *ExistsError
		if errors.As(err, &taken) && !exists && attempt == 0 {
			continue
		}
		delete(p.reads, name)
		var dirSync *DirSyncError
		switch {
		case errors.As(err, &dirSync):
			p.res.NotDurable = true
			p.errs = append(p.errs, &BackupNotDurableError{Path: path, Dir: dirSync.Dir, Err: dirSync.Err})
		case err != nil:
			p.errs = append(p.errs, &BackupWriteError{Path: path, Err: err})
			return false
		}
		p.res.Path = path
		p.res.Written = p.req.Env.PassphraseWrapFingerprints()
		return true
	}
}

// checkDayFile reports whether a file to replace is at the day file name, or
// why the pass must leave it.
func (p *backupPass) checkDayFile(name string, entries []os.DirEntry, listErr error) (bool, error) {
	path := filepath.Join(p.req.Dir, name)
	lst, err := os.Lstat(path)
	if errors.Is(err, fs.ErrNotExist) {
		return false, nil
	}
	if err != nil {
		return false, &BackupWriteError{Path: path, Err: err}
	}
	refuse := func(found string, reason DayFileReason) error {
		return &BackupDayFileError{Path: found, Name: name, Reason: reason}
	}
	if st, err := os.Stat(path); err == nil && isSameFile(st, p.vaultInfo) {
		return false, refuse(path, DayFileIsVault)
	}
	if !lst.Mode().IsRegular() {
		return false, refuse(path, DayFileNotRegular)
	}
	if listErr != nil {
		return false, &BackupWriteError{Path: path, Err: listErr}
	}
	if found, exact := listedName(entries, name); !exact {
		return false, refuse(filepath.Join(p.req.Dir, found), DayFileOtherName)
	}
	r := p.read(name)
	switch {
	case isUnreadable(r.err):
		return false, &BackupDayFileError{Path: path, Name: name, Reason: DayFileUnreadable, Err: r.err}
	case r.err != nil:
		return false, refuse(path, DayFileNotThisVault)
	case p.req.Record.Belongs(r.wraps, p.current):
		return true, nil
	case p.req.Record.IsUndecided(r.wraps, p.current):
		return false, refuse(path, DayFileUndecided)
	}
	return false, refuse(path, DayFileNotThisVault)
}

// listedName reports whether entries hold name byte for byte. When they do
// not, it returns the entry that differs from name only in letter case, or
// name itself when none does.
func listedName(entries []os.DirEntry, name string) (string, bool) {
	other := name
	for _, e := range entries {
		if e.Name() == name {
			return name, true
		}
		if other == name && strings.EqualFold(e.Name(), name) {
			other = e.Name()
		}
	}
	return other, false
}

func (p *backupPass) retain(names []string) {
	y, m, d := p.req.At.UTC().Date()
	today := time.Date(y, m, d, 0, 0, 0, 0, time.UTC)
	keep := BackupName(p.req.At)
	var failed []string
	var firstErr error
	for _, name := range retentionCandidates(names, keep, today) {
		r := p.read(name)
		if r.err != nil || isSameFile(r.info, p.vaultInfo) || !r.info.Mode().IsRegular() || !p.req.Record.Belongs(r.wraps, p.current) {
			continue
		}
		path := filepath.Join(p.req.Dir, name)
		outcome, err := removeIfUnchanged(path, r.info)
		switch outcome {
		case unlinkChanged:
			continue
		case unlinkFailed:
			failed = append(failed, path)
			if firstErr == nil {
				firstErr = err
			}
			continue
		}
		p.gone[name] = true
		p.res.Removed = append(p.res.Removed, path)
		if p.req.Record.IsCleanupTarget(r.wraps, p.current) {
			p.res.RemovedRetired = append(p.res.RemovedRetired, path)
		}
	}
	if len(failed) > 0 {
		p.errs = append(p.errs, &BackupPruneError{Paths: failed, Err: firstErr})
	}
}

// retentionCandidates returns the names past the BackupRetention newest dated
// names, counting keep, among names carrying a real day no later than today.
func retentionCandidates(names []string, keep string, today time.Time) []string {
	var dated []string
	for _, name := range names {
		if name == keep {
			continue
		}
		if day, ok := BackupDate(name); ok && !day.After(today) {
			dated = append(dated, name)
		}
	}
	sort.Sort(sort.Reverse(sort.StringSlice(dated)))
	if len(dated) < BackupRetention {
		return nil
	}
	return dated[BackupRetention-1:]
}

func (p *backupPass) clean(names []string, listErr error) {
	if listErr != nil {
		p.errs = append(p.errs, &BackupCleanupError{Dir: p.req.Dir, Err: listErr})
		return
	}
	var failed, unread []string
	changed := false
	for _, name := range names {
		if p.gone[name] {
			continue
		}
		r := p.read(name)
		path := filepath.Join(p.req.Dir, name)
		if isUnreadable(r.err) {
			unread = append(unread, path)
			continue
		}
		if r.err != nil || isSameFile(r.info, p.vaultInfo) || !p.req.Record.IsCleanupTarget(r.wraps, p.current) {
			continue
		}
		switch outcome, _ := removeIfUnchanged(path, r.info); outcome {
		case unlinkRemoved:
			p.gone[name] = true
			p.res.Cleaned = append(p.res.Cleaned, path)
		case unlinkChanged:
			changed = true
		case unlinkFailed:
			failed = append(failed, path)
		}
	}
	if len(failed) > 0 || len(unread) > 0 {
		p.errs = append(p.errs, &BackupCleanupError{Dir: p.req.Dir, Paths: failed, Unread: unread})
		return
	}
	if changed {
		return
	}
	p.res.CleanupCovered = append([]string{}, p.req.Record.Retired...)
}

func (p *backupPass) count(names []string) {
	n := 0
	for _, name := range names {
		if p.gone[name] {
			continue
		}
		r := p.read(name)
		if r.err == nil && !isSameFile(r.info, p.vaultInfo) && p.req.Record.IsUndecided(r.wraps, p.current) {
			n++
		}
	}
	p.res.UndecidedFiles = n
}

func decodeBackup(r io.Reader, path string, info os.FileInfo) (*vault.Envelope, error) {
	data, err := readCapped(r, path, info)
	if err != nil {
		return nil, err
	}
	return vault.Unmarshal(data)
}

func statVault(path string) os.FileInfo {
	if path == "" {
		return nil
	}
	info, err := os.Stat(path)
	if err != nil {
		return nil
	}
	return info
}

func isSameFile(info, vaultInfo os.FileInfo) bool {
	return info != nil && vaultInfo != nil && os.SameFile(info, vaultInfo)
}
