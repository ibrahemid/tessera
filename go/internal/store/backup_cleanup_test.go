package store

import (
	"errors"
	"io/fs"
	"os"
	"path/filepath"
	"runtime"
	"slices"
	"testing"
)

func owing(retired []string) BackupRecord {
	return BackupRecord{Retired: retired, CleanupOwed: true}
}

func TestCleanupDeletesRetiredWrapFilesAnyDate(t *testing.T) {
	lowerArgon2(t)
	dir := t.TempDir()
	old := sealOne(t, "old")
	cur := sealOne(t, "cur")
	targets := []string{
		plantBackup(t, dir, dayBefore(1), old),
		plantBackup(t, dir, dayBefore(400), old),
		plantBackup(t, dir, "tessera-backup-20991231.json", old),
		plantBackup(t, dir, "tessera-backup-20261300.json", old),
	}
	spared := []string{
		plantBackup(t, dir, "tessera-backup-20261119.json.bak", old),
		plantBackup(t, dir, "notes.json", old),
		plantBackup(t, dir, dayBefore(2), cur),
	}
	rec := owing(fingerprints(old))

	res, err := WriteBackup(BackupRequest{Dir: dir, Env: cur, At: passDay, Record: rec, Configured: true})
	if err != nil {
		t.Fatal(err)
	}
	got := slices.Clone(res.Cleaned)
	slices.Sort(got)
	slices.Sort(targets)
	if !slices.Equal(got, targets) {
		t.Errorf("cleaned %v, want %v", got, targets)
	}
	for _, path := range targets {
		assertGone(t, path)
	}
	for _, path := range append(spared, res.Path) {
		assertExists(t, path)
	}
	if !slices.Equal(res.CleanupCovered, rec.Retired) {
		t.Errorf("CleanupCovered = %v, want %v", res.CleanupCovered, rec.Retired)
	}
	rec.Cleaned(res.CleanupCovered)
	if rec.CleanupOwed {
		t.Error("the cleanup is still owed after a pass that deleted every target")
	}
}

func TestCleanupRunsWithoutADayWrite(t *testing.T) {
	lowerArgon2(t)
	dir := t.TempDir()
	old := sealOne(t, "old")
	cur := sealOne(t, "cur")
	target := plantBackup(t, dir, dayBefore(1), old)
	foreign := plantBackup(t, dir, BackupName(passDay), sealOne(t, "foreign"))

	res, err := WriteBackup(BackupRequest{Dir: dir, Env: cur, At: passDay, Record: owing(fingerprints(old)), Configured: true})
	var dayErr *BackupDayFileError
	if !errors.As(err, &dayErr) {
		t.Fatalf("WriteBackup = %v, want the foreign day file refused", err)
	}
	assertGone(t, target)
	assertExists(t, foreign)
	if res.CleanupCovered == nil {
		t.Error("the cleanup after a refused day write did not cover the retired wraps")
	}

	target = plantBackup(t, dir, dayBefore(2), old)
	res, err = CleanBackups(BackupRequest{Dir: dir, Env: cur, At: passDay, Record: owing(fingerprints(old)), Configured: true})
	if err != nil {
		t.Fatal(err)
	}
	assertGone(t, target)
	if res.Path != "" || len(dirNames(t, dir)) != 1 {
		t.Errorf("CleanBackups wrote %q; files = %v", res.Path, dirNames(t, dir))
	}
}

func TestCleanupKeepsSupersededAndUndecidedFiles(t *testing.T) {
	lowerArgon2(t)
	dir := t.TempDir()
	retired := sealOne(t, "retired")
	superseded := sealOne(t, "superseded")
	undecided := sealOne(t, "undecided")
	cur := sealOne(t, "cur")
	target := plantBackup(t, dir, dayBefore(1), retired)
	kept := []string{
		plantBackup(t, dir, dayBefore(2), superseded),
		plantBackup(t, dir, dayBefore(3), undecided),
		plantBackup(t, dir, dayBefore(4), rewrap(t, cur, true, wrapJSON(t, retired))),
	}
	rec := BackupRecord{
		Retired:     fingerprints(retired),
		Superseded:  fingerprints(superseded),
		Undecided:   fingerprints(undecided),
		CleanupOwed: true,
	}

	res, err := WriteBackup(BackupRequest{Dir: dir, Env: cur, At: passDay, Record: rec, Configured: true})
	if err != nil {
		t.Fatal(err)
	}
	if !slices.Equal(res.Cleaned, []string{target}) {
		t.Errorf("cleaned %v, want only %s", res.Cleaned, target)
	}
	for _, path := range kept {
		assertExists(t, path)
	}
}

func TestCleanupFailureKeepsCleanupOwed(t *testing.T) {
	lowerArgon2(t)
	old := sealOne(t, "old")
	cur := sealOne(t, "cur")

	t.Run("delete fails", func(t *testing.T) {
		dir := t.TempDir()
		stuck := plantBackup(t, dir, dayBefore(1), old)
		other := plantBackup(t, dir, dayBefore(2), old)
		remove := removeFile
		removeFile = func(path string) error {
			if path == stuck {
				return fs.ErrPermission
			}
			return remove(path)
		}
		t.Cleanup(func() { removeFile = remove })

		rec := owing(fingerprints(old))
		res, err := WriteBackup(BackupRequest{Dir: dir, Env: cur, At: passDay, Record: rec, Configured: true})
		var cleanErr *BackupCleanupError
		if !errors.As(err, &cleanErr) || !slices.Equal(cleanErr.Paths, []string{stuck}) || cleanErr.Dir != dir {
			t.Fatalf("WriteBackup = %v, want a *BackupCleanupError naming %s", err, stuck)
		}
		if res.CleanupCovered != nil {
			t.Errorf("CleanupCovered = %v after a failed delete", res.CleanupCovered)
		}
		rec.Cleaned(res.CleanupCovered)
		if !rec.CleanupOwed {
			t.Error("a failed cleanup cleared the debt")
		}
		assertExists(t, stuck)
		assertGone(t, other)
		if res.Path == "" {
			t.Error("the day file was not written")
		}
	})

	t.Run("listing fails", func(t *testing.T) {
		if runtime.GOOS == "windows" || os.Getuid() == 0 {
			t.Skip("needs a folder the user can open but not list")
		}
		dir := t.TempDir()
		stuck := plantBackup(t, dir, dayBefore(1), old)
		if err := os.Chmod(dir, 0o300); err != nil {
			t.Fatal(err)
		}
		t.Cleanup(func() { os.Chmod(dir, 0o700) })

		rec := owing(fingerprints(old))
		res, err := CleanBackups(BackupRequest{Dir: dir, Env: cur, At: passDay, Record: rec, Configured: true})
		var cleanErr *BackupCleanupError
		if !errors.As(err, &cleanErr) || cleanErr.Err == nil {
			t.Fatalf("CleanBackups = %v, want a *BackupCleanupError for the listing", err)
		}
		if res.CleanupCovered != nil {
			t.Errorf("CleanupCovered = %v after a failed listing", res.CleanupCovered)
		}
		os.Chmod(dir, 0o700)
		assertExists(t, stuck)
	})
}

func TestCleanupErrorNamesTheFilesAndTheFolder(t *testing.T) {
	one := &BackupCleanupError{Dir: "/b", Paths: []string{"/b/tessera-backup-20260101.json"}}
	if got, want := one.Error(), "store: could not delete 1 backup in /b that opens with a passphrase this vault no longer uses: /b/tessera-backup-20260101.json; delete it, or tess tries again at the next change"; got != want {
		t.Errorf("Error() = %q, want %q", got, want)
	}
	two := &BackupCleanupError{Dir: "/b", Paths: []string{"/b/x", "/b/y"}}
	if got, want := two.Error(), "store: could not delete 2 backups in /b that open with a passphrase this vault no longer uses: /b/x, /b/y; delete them, or tess tries again at the next change"; got != want {
		t.Errorf("Error() = %q, want %q", got, want)
	}
	listing := &BackupCleanupError{Dir: "/b", Err: fs.ErrPermission}
	if !errors.Is(listing, fs.ErrPermission) {
		t.Errorf("listing error does not unwrap: %v", listing)
	}
}

func TestRotationThenBackupThenWriteKeepsThirty(t *testing.T) {
	lowerArgon2(t)
	dir := t.TempDir()
	old := sealOne(t, "old")
	cur := sealOne(t, "cur")
	for i := 1; i < BackupRetention; i++ {
		plantBackup(t, dir, dayBefore(i), old)
	}
	foreign := plantBackup(t, dir, dayBefore(BackupRetention+5), sealOne(t, "foreign"))

	var rec BackupRecord
	rec.Observe(fingerprints(old))
	rec.Retire(fingerprints(old), fingerprints(cur))
	rec.Observe(fingerprints(cur))
	if !rec.CleanupOwed {
		t.Fatal("the rotation owes no cleanup")
	}
	for day := 0; day < BackupRetention+10; day++ {
		res, err := WriteBackup(BackupRequest{Dir: dir, Env: cur, At: passDay.AddDate(0, 0, day), Record: rec, Configured: true})
		if err != nil {
			t.Fatalf("day %d: %v", day, err)
		}
		rec.Backed(res.Written, res.Digest)
		rec.Cleaned(res.CleanupCovered)
		if day == 0 && (len(res.Cleaned) != BackupRetention-1 || rec.CleanupOwed) {
			t.Fatalf("the first pass after the rotation cleaned %d files, owed %v", len(res.Cleaned), rec.CleanupOwed)
		}
	}
	names, err := ListBackups(dir)
	if err != nil {
		t.Fatal(err)
	}
	if len(names) != BackupRetention+1 {
		t.Fatalf("kept %d names, want %d own files and the foreign one: %v", len(names), BackupRetention, names)
	}
	assertExists(t, foreign)
	for _, name := range names {
		if path := filepath.Join(dir, name); path != foreign && openIssuer(t, path) != "cur" {
			t.Errorf("%s is not a backup of the rotated vault", name)
		}
	}
}

func TestCleanupAfterFolderReturns(t *testing.T) {
	lowerArgon2(t)
	parent := t.TempDir()
	dir := filepath.Join(parent, "backups")
	away := filepath.Join(parent, "unmounted")
	if err := os.Mkdir(dir, 0o700); err != nil {
		t.Fatal(err)
	}
	old := sealOne(t, "old")
	cur := sealOne(t, "cur")
	target := plantBackup(t, dir, dayBefore(1), old)
	if err := os.Rename(dir, away); err != nil {
		t.Fatal(err)
	}

	rec := owing(fingerprints(old))
	res, err := WriteBackup(BackupRequest{Dir: dir, Env: cur, At: passDay, Record: rec, Configured: true})
	var dirErr *BackupDirError
	if !errors.As(err, &dirErr) || res != nil {
		t.Fatalf("WriteBackup to a missing folder = %+v, %v", res, err)
	}
	if !rec.CleanupOwed {
		t.Fatal("the debt was cleared while the folder was gone")
	}

	if err := os.Rename(away, dir); err != nil {
		t.Fatal(err)
	}
	res, err = WriteBackup(BackupRequest{Dir: dir, Env: cur, At: passDay.AddDate(0, 0, 1), Record: rec, Configured: true})
	if err != nil {
		t.Fatal(err)
	}
	assertGone(t, target)
	rec.Cleaned(res.CleanupCovered)
	if rec.CleanupOwed {
		t.Error("the cleanup is still owed after the folder came back")
	}
}

func TestCleanupSkipsUnreadableFiles(t *testing.T) {
	lowerArgon2(t)
	dir := t.TempDir()
	old := sealOne(t, "old")
	cur := sealOne(t, "cur")
	target := plantBackup(t, dir, dayBefore(1), old)
	garbage := filepath.Join(dir, dayBefore(2))
	if err := os.WriteFile(garbage, []byte("not a vault"), 0o600); err != nil {
		t.Fatal(err)
	}
	outside := plantBackup(t, t.TempDir(), "outside.json", old)
	link := filepath.Join(dir, dayBefore(3))
	linked := os.Symlink(outside, link) == nil
	folder := filepath.Join(dir, dayBefore(4))
	if err := os.Mkdir(folder, 0o700); err != nil {
		t.Fatal(err)
	}

	res, err := WriteBackup(BackupRequest{Dir: dir, Env: cur, At: passDay, Record: owing(fingerprints(old)), Configured: true})
	if err != nil {
		t.Fatal(err)
	}
	if !slices.Equal(res.Cleaned, []string{target}) {
		t.Errorf("cleaned %v, want only %s", res.Cleaned, target)
	}
	assertExists(t, garbage)
	assertExists(t, folder)
	assertExists(t, outside)
	if linked {
		assertExists(t, link)
	}
	if res.CleanupCovered == nil {
		t.Error("skipped unreadable files kept the cleanup owed")
	}
}

func TestNoRecordDeletesNothing(t *testing.T) {
	lowerArgon2(t)
	dir := t.TempDir()
	old := sealOne(t, "old")
	var planted []string
	for i := 1; i <= BackupRetention+10; i++ {
		planted = append(planted, plantBackup(t, dir, dayBefore(i), old))
	}
	planted = append(planted, plantBackup(t, dir, "tessera-backup-20991231.json", old))

	res, err := WriteBackup(BackupRequest{Dir: dir, Env: sealOne(t, "cur"), At: passDay, Configured: true})
	if err != nil {
		t.Fatal(err)
	}
	if len(res.Removed) != 0 || len(res.Cleaned) != 0 {
		t.Errorf("removed %v, cleaned %v", res.Removed, res.Cleaned)
	}
	for _, path := range planted {
		assertExists(t, path)
	}
}

func TestCleanupSparesTheVault(t *testing.T) {
	lowerArgon2(t)
	old := sealOne(t, "old")
	cur := sealOne(t, "cur")

	t.Run("in the folder", func(t *testing.T) {
		dir := t.TempDir()
		vaultPath := filepath.Join(dir, dayBefore(5))
		if err := Save(vaultPath, old); err != nil {
			t.Fatal(err)
		}
		target := plantBackup(t, dir, dayBefore(1), old)
		res, err := CleanBackups(BackupRequest{Dir: dir, VaultPath: vaultPath, Env: cur, At: passDay, Record: owing(fingerprints(old)), Configured: true})
		if err != nil {
			t.Fatal(err)
		}
		assertExists(t, vaultPath)
		assertGone(t, target)
		if slices.Contains(res.Cleaned, vaultPath) {
			t.Errorf("cleaned lists the vault: %v", res.Cleaned)
		}
	})

	t.Run("hard link", func(t *testing.T) {
		dir := t.TempDir()
		vaultPath := filepath.Join(t.TempDir(), "vault.json")
		if err := Save(vaultPath, old); err != nil {
			t.Fatal(err)
		}
		alias := filepath.Join(dir, dayBefore(5))
		if err := os.Link(vaultPath, alias); err != nil {
			t.Skipf("hard links unavailable: %v", err)
		}
		if _, err := CleanBackups(BackupRequest{Dir: dir, VaultPath: vaultPath, Env: cur, At: passDay, Record: owing(fingerprints(old)), Configured: true}); err != nil {
			t.Fatal(err)
		}
		assertExists(t, alias)
	})
}

func TestCleanupInOtherFolderKeepsOwed(t *testing.T) {
	lowerArgon2(t)
	dir := t.TempDir()
	old := sealOne(t, "old")
	target := plantBackup(t, dir, dayBefore(1), old)

	rec := owing(fingerprints(old))
	res, err := WriteBackup(BackupRequest{Dir: dir, Env: sealOne(t, "cur"), At: passDay, Record: rec})
	if err != nil {
		t.Fatal(err)
	}
	if res.CleanupCovered != nil || len(res.Cleaned) != 0 {
		t.Errorf("a pass in another folder cleaned %v, covering %v", res.Cleaned, res.CleanupCovered)
	}
	assertExists(t, target)
	rec.Cleaned(res.CleanupCovered)
	if !rec.CleanupOwed {
		t.Error("a pass in another folder cleared the debt")
	}
}

func TestUndecidedFilesCounted(t *testing.T) {
	lowerArgon2(t)
	cur := sealOne(t, "cur")
	undecided := sealOne(t, "undecided")
	plant := func(t *testing.T) string {
		dir := t.TempDir()
		plantBackup(t, dir, dayBefore(1), undecided)
		plantBackup(t, dir, dayBefore(2), undecided)
		plantBackup(t, dir, "tessera-backup-20991231.json", undecided)
		plantBackup(t, dir, "undecided.json", undecided)
		plantBackup(t, dir, dayBefore(3), rewrap(t, undecided, true, wrapJSON(t, cur)))
		plantBackup(t, dir, dayBefore(4), sealOne(t, "foreign"))
		plantBackup(t, dir, dayBefore(5), cur)
		return dir
	}
	rec := BackupRecord{Undecided: fingerprints(undecided)}

	t.Run("configured", func(t *testing.T) {
		dir := plant(t)
		res, err := WriteBackup(BackupRequest{Dir: dir, Env: cur, At: passDay, Record: rec, Configured: true})
		if err != nil {
			t.Fatal(err)
		}
		if res.UndecidedFiles != 3 {
			t.Errorf("UndecidedFiles = %d, want 3", res.UndecidedFiles)
		}
		res, err = CleanBackups(BackupRequest{Dir: dir, Env: cur, At: passDay, Record: rec, Configured: true})
		if err != nil || res.UndecidedFiles != 3 {
			t.Errorf("CleanBackups counted %d, %v", res.UndecidedFiles, err)
		}
	})

	t.Run("nothing undecided", func(t *testing.T) {
		res, err := WriteBackup(BackupRequest{Dir: plant(t), Env: cur, At: passDay, Configured: true})
		if err != nil {
			t.Fatal(err)
		}
		if res.UndecidedFiles != -1 {
			t.Errorf("UndecidedFiles = %d, want -1", res.UndecidedFiles)
		}
	})

	t.Run("other folder", func(t *testing.T) {
		res, err := WriteBackup(BackupRequest{Dir: plant(t), Env: cur, At: passDay, Record: rec})
		if err != nil {
			t.Fatal(err)
		}
		if res.UndecidedFiles != -1 {
			t.Errorf("UndecidedFiles = %d, want -1", res.UndecidedFiles)
		}
	})
}
