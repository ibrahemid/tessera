//go:build unix

package store

import (
	"os"
	"path/filepath"
	"slices"
	"testing"
	"time"

	"golang.org/x/sys/unix"
)

type tempFixture struct {
	name string
	make func(t *testing.T, path string)
	gone bool
}

func ageBy(t *testing.T, path string, d time.Duration) {
	t.Helper()
	old := time.Now().Add(-d)
	tv := []unix.Timeval{unix.NsecToTimeval(old.UnixNano()), unix.NsecToTimeval(old.UnixNano())}
	if err := unix.Lutimes(path, tv); err != nil {
		t.Fatal(err)
	}
}

func writeMode(t *testing.T, path string, mode os.FileMode) {
	t.Helper()
	if err := os.WriteFile(path, []byte("partial"), mode); err != nil {
		t.Fatal(err)
	}
	if err := os.Chmod(path, mode); err != nil {
		t.Fatal(err)
	}
}

func staleFile(mode os.FileMode, age time.Duration) func(t *testing.T, p string) {
	return func(t *testing.T, p string) { writeMode(t, p, mode); ageBy(t, p, age) }
}

func staleLink(target string) func(t *testing.T, p string) {
	return func(t *testing.T, p string) {
		if err := os.Symlink(target, p); err != nil {
			t.Fatal(err)
		}
		ageBy(t, p, 25*time.Hour)
	}
}

func staleDir(t *testing.T, p string) {
	if err := os.Mkdir(p, 0o700); err != nil {
		t.Fatal(err)
	}
	ageBy(t, p, 25*time.Hour)
}

func staleTempFixtures(target string) []tempFixture {
	return []tempFixture{
		{".tess-1001.tmp", staleFile(0o600, 25*time.Hour), true},
		{".tess-1002.tmp", staleFile(0o600, 23*time.Hour), false},
		{".tess-1003.tmp", staleFile(0o644, 25*time.Hour), false},
		{".tess-1004.tmp", staleLink(target), false},
		{".tess-1005.tmp", staleDir, false},
		{".tess-abc.tmp", staleFile(0o600, 25*time.Hour), false},
		{"notes.tmp", staleFile(0o600, 25*time.Hour), false},
		{".tessera-backup-1001.tmp", staleFile(0o600, 25*time.Hour), false},
	}
}

func backupTempFixtures(target string) []tempFixture {
	return []tempFixture{
		{".tessera-backup-Ab12.tmp", staleFile(0o600, 25*time.Hour), true},
		{".tessera-backup-1001.tmp", staleFile(0o600, 25*time.Hour), true},
		{".tessera-backup-Ab13.tmp", staleFile(0o600, 23*time.Hour), false},
		{".tessera-backup-Ab14.tmp", staleFile(0o644, 25*time.Hour), false},
		{".tessera-backup-Ab15.tmp", staleLink(target), false},
		{".tessera-backup-Ab16.tmp", staleDir, false},
		{".tessera-backup-a_b.tmp", staleFile(0o600, 25*time.Hour), false},
		{".tess-1001.tmp", staleFile(0o600, 25*time.Hour), false},
		{"tessera-backup-20261120.json.tmp", staleFile(0o600, 25*time.Hour), false},
	}
}

func plantTemps(t *testing.T, dir string, fixtures func(target string) []tempFixture) []tempFixture {
	t.Helper()
	target := filepath.Join(t.TempDir(), "elsewhere")
	writeMode(t, target, 0o600)
	ageBy(t, target, 25*time.Hour)
	planted := fixtures(target)
	for _, f := range planted {
		f.make(t, filepath.Join(dir, f.name))
	}
	t.Cleanup(func() {
		if _, err := os.Stat(target); err != nil {
			t.Errorf("the link target outside the folder was removed: %v", err)
		}
	})
	return planted
}

func checkTemps(t *testing.T, dir string, fixtures []tempFixture) {
	t.Helper()
	for _, f := range fixtures {
		_, err := os.Lstat(filepath.Join(dir, f.name))
		if f.gone && err == nil {
			t.Errorf("%s was left behind", f.name)
		}
		if !f.gone && err != nil {
			t.Errorf("%s was removed: %v", f.name, err)
		}
	}
}

func TestSaveRemovesItsOwnStaleTempFiles(t *testing.T) {
	dir := t.TempDir()
	fixtures := plantTemps(t, dir, staleTempFixtures)
	if err := Save(filepath.Join(dir, "vault.json"), sealOne(t, "x")); err != nil {
		t.Fatal(err)
	}
	checkTemps(t, dir, fixtures)
}

func TestSweepRemovesOnlyBackupTemps(t *testing.T) {
	lowerArgon2(t)
	dir := t.TempDir()
	fixtures := plantTemps(t, dir, backupTempFixtures)
	if _, err := WriteBackup(BackupRequest{Dir: dir, Env: sealOne(t, "x"), At: time.Now()}); err != nil {
		t.Fatal(err)
	}
	checkTemps(t, dir, fixtures)
	if names := dirNames(t, dir); !slices.Contains(names, BackupName(time.Now())) {
		t.Errorf("no backup written: %v", names)
	}
}

func TestSweepSparesTempsOfAnotherUser(t *testing.T) {
	dir := t.TempDir()
	path := filepath.Join(dir, ".tessera-backup-Ab12.tmp")
	staleFile(0o600, 25*time.Hour)(t, path)
	uid := currentUID
	currentUID = func() int { return uid() + 1 }
	t.Cleanup(func() { currentUID = uid })

	removeStaleBackupTemps(dir, time.Now())
	if _, err := os.Lstat(path); err != nil {
		t.Errorf("a temp file owned by another user was removed: %v", err)
	}
}
