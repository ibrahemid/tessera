package store

import (
	"bytes"
	"errors"
	"io/fs"
	"os"
	"path/filepath"
	"runtime"
	"strings"
	"testing"
	"time"

	"github.com/ibrahemid/tessera/go/internal/store/storetest"
)

type fakeEntry string

func (e fakeEntry) Name() string               { return string(e) }
func (e fakeEntry) IsDir() bool                { return false }
func (e fakeEntry) Type() fs.FileMode          { return 0 }
func (e fakeEntry) Info() (fs.FileInfo, error) { return nil, fs.ErrNotExist }

func dayFile(dir string) string { return filepath.Join(dir, BackupName(passDay)) }

func assertDayFileRefused(t *testing.T, res *BackupResult, err error, path string, reason DayFileReason) {
	t.Helper()
	var dayErr *BackupDayFileError
	if !errors.As(err, &dayErr) || dayErr.Reason != reason || dayErr.Path != path {
		t.Fatalf("WriteBackup = %v, want a *BackupDayFileError for %s with reason %d", err, path, reason)
	}
	if res == nil || res.Path != "" || res.Written != nil || len(res.Removed) != 0 {
		t.Errorf("result = %+v, want nothing written or removed", res)
	}
}

func assertUnchanged(t *testing.T, path string, want []byte) {
	t.Helper()
	if got := readBytes(t, path); !bytes.Equal(got, want) {
		t.Errorf("%s changed", filepath.Base(path))
	}
}

func TestBackupReplacesOwnDayFile(t *testing.T) {
	lowerArgon2(t)
	dir := t.TempDir()
	env := sealOne(t, "first")
	if _, err := WriteBackup(BackupRequest{Dir: dir, Env: env, At: passDay}); err != nil {
		t.Fatal(err)
	}
	res, err := WriteBackup(BackupRequest{Dir: dir, Env: withIssuer(t, env, "second"), At: passDay.Add(11 * time.Hour)})
	if err != nil {
		t.Fatal(err)
	}
	if got := dirNames(t, dir); len(got) != 1 || got[0] != BackupName(passDay) {
		t.Fatalf("files = %v", got)
	}
	if got := openIssuer(t, res.Path); got != "second" {
		t.Errorf("the day file holds %s, want the later write", got)
	}
	storetest.AssertOwnerOnly(t, res.Path)
	assertNoTempFiles(t, dir)
}

func TestBackupReplacesDayFileWithSupersededWrap(t *testing.T) {
	lowerArgon2(t)
	dir := t.TempDir()
	old := sealOne(t, "old")
	plantBackup(t, dir, BackupName(passDay), old)
	cur := sealOne(t, "cur")

	res, err := WriteBackup(BackupRequest{Dir: dir, Env: cur, At: passDay, Record: BackupRecord{Superseded: fingerprints(old)}})
	if err != nil {
		t.Fatal(err)
	}
	if got := openIssuer(t, res.Path); got != "cur" {
		t.Errorf("the day file holds %s", got)
	}
}

func TestBackupReplacesDayFileWithRetiredWrap(t *testing.T) {
	lowerArgon2(t)
	dir := t.TempDir()
	old := sealOne(t, "old")
	plantBackup(t, dir, BackupName(passDay), old)
	cur := sealOne(t, "cur")

	res, err := WriteBackup(BackupRequest{Dir: dir, Env: cur, At: passDay, Record: BackupRecord{Retired: fingerprints(old)}})
	if err != nil {
		t.Fatal(err)
	}
	if got := openIssuer(t, res.Path); got != "cur" {
		t.Errorf("the day file holds %s", got)
	}
}

func TestBackupRefusesForeignDayFile(t *testing.T) {
	lowerArgon2(t)
	dir := t.TempDir()
	path := plantBackup(t, dir, BackupName(passDay), sealOne(t, "foreign"))
	before := readBytes(t, path)

	res, err := WriteBackup(BackupRequest{Dir: dir, Env: sealOne(t, "cur"), At: passDay})
	assertDayFileRefused(t, res, err, path, DayFileNotThisVault)
	assertUnchanged(t, path, before)
	if msg := err.Error(); !strings.Contains(msg, "is a backup of another vault; move or rename it") {
		t.Errorf("message = %q", msg)
	}
	assertNoTempFiles(t, dir)
}

func TestBackupReportsAnUnreadableDayFile(t *testing.T) {
	if runtime.GOOS == "windows" || os.Getuid() == 0 {
		t.Skip("file modes do not block reads here")
	}
	lowerArgon2(t)
	dir := t.TempDir()
	env := sealOne(t, "cur")
	path := plantBackup(t, dir, BackupName(passDay), env)
	before := readBytes(t, path)
	if err := os.Chmod(path, 0); err != nil {
		t.Fatal(err)
	}
	t.Cleanup(func() { os.Chmod(path, 0o600) })

	res, err := WriteBackup(BackupRequest{Dir: dir, Env: env, At: passDay})
	assertDayFileRefused(t, res, err, path, DayFileUnreadable)
	if !errors.Is(err, fs.ErrPermission) {
		t.Errorf("WriteBackup = %v, want the read failure", err)
	}
	if msg := err.Error(); !strings.Contains(msg, "could not read "+path+" (permission denied); make it readable, or move or rename it") {
		t.Errorf("message = %q", msg)
	}
	if err := os.Chmod(path, 0o600); err != nil {
		t.Fatal(err)
	}
	assertUnchanged(t, path, before)
}

func TestBackupRefusesUndecidedDayFile(t *testing.T) {
	lowerArgon2(t)
	dir := t.TempDir()
	other := sealOne(t, "other")
	path := plantBackup(t, dir, BackupName(passDay), other)
	before := readBytes(t, path)

	res, err := WriteBackup(BackupRequest{Dir: dir, Env: sealOne(t, "cur"), At: passDay, Record: BackupRecord{Undecided: fingerprints(other)}})
	assertDayFileRefused(t, res, err, path, DayFileUndecided)
	assertUnchanged(t, path, before)
}

func TestBackupRefusesUnverifiedOnlyDayFile(t *testing.T) {
	lowerArgon2(t)
	dir := t.TempDir()
	other := sealOne(t, "other")
	path := plantBackup(t, dir, BackupName(passDay), other)
	before := readBytes(t, path)

	res, err := WriteBackup(BackupRequest{Dir: dir, Env: sealOne(t, "cur"), At: passDay, Record: BackupRecord{Unverified: fingerprints(other)}})
	assertDayFileRefused(t, res, err, path, DayFileNotThisVault)
	assertUnchanged(t, path, before)
}

func TestBackupRefusesTheVaultAsDayFile(t *testing.T) {
	lowerArgon2(t)
	env := sealOne(t, "vault")

	t.Run("same name", func(t *testing.T) {
		dir := t.TempDir()
		vaultPath := dayFile(dir)
		if err := Save(vaultPath, env); err != nil {
			t.Fatal(err)
		}
		before := readBytes(t, vaultPath)
		res, err := WriteBackup(BackupRequest{Dir: dir, VaultPath: vaultPath, Env: env, At: passDay})
		assertDayFileRefused(t, res, err, vaultPath, DayFileIsVault)
		assertUnchanged(t, vaultPath, before)
	})

	t.Run("hard link", func(t *testing.T) {
		dir := t.TempDir()
		vaultPath := filepath.Join(t.TempDir(), "vault.json")
		if err := Save(vaultPath, env); err != nil {
			t.Fatal(err)
		}
		if err := os.Link(vaultPath, dayFile(dir)); err != nil {
			t.Skipf("hard links unavailable: %v", err)
		}
		before := readBytes(t, vaultPath)
		res, err := WriteBackup(BackupRequest{Dir: dir, VaultPath: vaultPath, Env: env, At: passDay})
		assertDayFileRefused(t, res, err, dayFile(dir), DayFileIsVault)
		assertUnchanged(t, vaultPath, before)
		a, _ := os.Stat(vaultPath)
		b, _ := os.Stat(dayFile(dir))
		if !os.SameFile(a, b) {
			t.Error("the link to the vault was replaced")
		}
	})
}

func TestBackupRefusesCaseOnlyName(t *testing.T) {
	name := BackupName(passDay)
	upper := strings.ToUpper(name)
	cases := []struct {
		entries   []os.DirEntry
		wantName  string
		wantExact bool
	}{
		{[]os.DirEntry{fakeEntry(name)}, name, true},
		{[]os.DirEntry{fakeEntry(upper), fakeEntry(name)}, name, true},
		{[]os.DirEntry{fakeEntry(upper)}, upper, false},
		{[]os.DirEntry{fakeEntry("notes.json")}, name, false},
		{nil, name, false},
	}
	for _, c := range cases {
		if got, exact := listedName(c.entries, name); got != c.wantName || exact != c.wantExact {
			t.Errorf("listedName(%v) = %s, %v, want %s, %v", c.entries, got, exact, c.wantName, c.wantExact)
		}
	}

	lowerArgon2(t)
	dir := t.TempDir()
	env := sealOne(t, "own")
	path := plantBackup(t, dir, name, env)
	before := readBytes(t, path)
	p := &backupPass{
		req:   BackupRequest{Dir: dir, Env: env, At: passDay},
		reads: map[string]backupRead{},
		res:   &BackupResult{},
	}
	exists, err := p.checkDayFile(name, []os.DirEntry{fakeEntry(upper)}, nil)
	var dayErr *BackupDayFileError
	if exists || !errors.As(err, &dayErr) || dayErr.Reason != DayFileOtherName || dayErr.Path != filepath.Join(dir, upper) || dayErr.Name != name {
		t.Fatalf("checkDayFile with only %s listed = %v, %v, want a refusal naming it", upper, exists, err)
	}
	if msg := err.Error(); !strings.Contains(msg, upper) || !strings.Contains(msg, "differs from "+name+" only in letter case") {
		t.Errorf("message = %q", msg)
	}
	assertUnchanged(t, path, before)
}

func caseInsensitiveVolume(t *testing.T, dir string) bool {
	t.Helper()
	probe := filepath.Join(dir, "case-probe")
	touch(t, probe)
	defer os.Remove(probe)
	_, err := os.Lstat(filepath.Join(dir, "CASE-PROBE"))
	return err == nil
}

func TestBackupRefusesCaseOnlyNameOnVolume(t *testing.T) {
	dir := t.TempDir()
	if !caseInsensitiveVolume(t, dir) {
		t.Skip("the temp volume is case-sensitive")
	}
	lowerArgon2(t)
	env := sealOne(t, "own")
	other := "Tessera-Backup-" + strings.TrimPrefix(BackupName(passDay), "tessera-backup-")
	path := plantBackup(t, dir, other, env)
	before := readBytes(t, path)

	res, err := WriteBackup(BackupRequest{Dir: dir, Env: env, At: passDay})
	assertDayFileRefused(t, res, err, path, DayFileOtherName)
	assertUnchanged(t, path, before)
	if got := dirNames(t, dir); len(got) != 1 || got[0] != other {
		t.Errorf("files = %v, want only %s", got, other)
	}
}

func TestBackupRefusesSymlinkOrDirectoryDayFile(t *testing.T) {
	lowerArgon2(t)
	env := sealOne(t, "own")

	t.Run("symlink", func(t *testing.T) {
		dir := t.TempDir()
		target := plantBackup(t, t.TempDir(), "elsewhere.json", env)
		before := readBytes(t, target)
		symlinkOrSkip(t, target, dayFile(dir))
		res, err := WriteBackup(BackupRequest{Dir: dir, Env: withIssuer(t, env, "next"), At: passDay})
		assertDayFileRefused(t, res, err, dayFile(dir), DayFileNotRegular)
		assertUnchanged(t, target, before)
		if info, err := os.Lstat(dayFile(dir)); err != nil || info.Mode()&fs.ModeSymlink == 0 {
			t.Errorf("the symlink was replaced: %v %v", info, err)
		}
	})

	t.Run("directory", func(t *testing.T) {
		dir := t.TempDir()
		if err := os.Mkdir(dayFile(dir), 0o700); err != nil {
			t.Fatal(err)
		}
		res, err := WriteBackup(BackupRequest{Dir: dir, Env: env, At: passDay})
		assertDayFileRefused(t, res, err, dayFile(dir), DayFileNotRegular)
		if info, err := os.Lstat(dayFile(dir)); err != nil || !info.IsDir() {
			t.Errorf("the directory was replaced: %v %v", info, err)
		}
	})
}

func TestBackupRefusesUnparsableDayFile(t *testing.T) {
	lowerArgon2(t)
	for _, content := range []string{"not json", "{}", ""} {
		dir := t.TempDir()
		path := dayFile(dir)
		if err := os.WriteFile(path, []byte(content), 0o600); err != nil {
			t.Fatal(err)
		}
		res, err := WriteBackup(BackupRequest{Dir: dir, Env: sealOne(t, "own"), At: passDay})
		assertDayFileRefused(t, res, err, path, DayFileNotThisVault)
		assertUnchanged(t, path, []byte(content))
	}
}
