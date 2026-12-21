package store

import (
	"os"
	"path/filepath"
	"testing"
	"time"
)

var stampTime = time.Date(2026, 11, 20, 9, 0, 0, 0, time.UTC)

func plantStamped(t *testing.T, path string, data []byte, mtime time.Time) os.FileInfo {
	t.Helper()
	if err := os.WriteFile(path, data, 0o600); err != nil {
		t.Fatal(err)
	}
	if err := os.Chtimes(path, mtime, mtime); err != nil {
		t.Fatal(err)
	}
	return statOpen(t, path)
}

// statOpen describes path through an open handle, as the backup reader does:
// on Windows an os.Lstat result looks up its file identity by name only when
// os.SameFile first compares it.
func statOpen(t *testing.T, path string) os.FileInfo {
	t.Helper()
	f, err := os.Open(path)
	if err != nil {
		t.Fatal(err)
	}
	defer f.Close()
	info, err := f.Stat()
	if err != nil {
		t.Fatal(err)
	}
	return info
}

func assertUnlink(t *testing.T, path string, read os.FileInfo, want unlinkOutcome) {
	t.Helper()
	got, err := removeIfUnchanged(path, read)
	if got != want || err != nil {
		t.Fatalf("removeIfUnchanged = %d, %v; want %d, nil", got, err, want)
	}
}

func TestUnlinkKeepsAFileRewrittenInPlace(t *testing.T) {
	path := filepath.Join(t.TempDir(), "tessera-backup-20261120.json")
	read := plantStamped(t, path, []byte("before"), stampTime)
	now := plantStamped(t, path, []byte("after!"), stampTime.Add(time.Second))
	if !os.SameFile(read, now) || now.Size() != read.Size() {
		t.Fatal("the rewrite did not keep the inode and the size")
	}

	assertUnlink(t, path, read, unlinkChanged)
	assertExists(t, path)
}

func TestUnlinkKeepsAFileThatChangedSizeOnly(t *testing.T) {
	path := filepath.Join(t.TempDir(), "tessera-backup-20261120.json")
	read := plantStamped(t, path, []byte("before"), stampTime)
	now := plantStamped(t, path, []byte("after, longer"), stampTime)
	if !os.SameFile(read, now) || !now.ModTime().Equal(read.ModTime()) {
		t.Fatal("the rewrite did not keep the inode and the modification time")
	}

	assertUnlink(t, path, read, unlinkChanged)
	assertExists(t, path)
}

func TestUnlinkKeepsASameSizeFileSwappedIn(t *testing.T) {
	dir := t.TempDir()
	path := filepath.Join(dir, "tessera-backup-20261120.json")
	read := plantStamped(t, path, []byte("before"), stampTime)
	swap := filepath.Join(dir, "swap.json")
	plantStamped(t, swap, []byte("other!"), stampTime)
	if err := os.Rename(swap, path); err != nil {
		t.Fatal(err)
	}
	now := statOpen(t, path)
	if os.SameFile(read, now) || now.Size() != read.Size() || !now.ModTime().Equal(read.ModTime()) {
		t.Fatal("the swapped-in file differs in more than its identity")
	}

	assertUnlink(t, path, read, unlinkChanged)
	if got := string(readBytes(t, path)); got != "other!" {
		t.Errorf("%s holds %q, want the file swapped in", path, got)
	}
}

func TestUnlinkKeepsACopySwappedInAfterTheBackupRead(t *testing.T) {
	lowerArgon2(t)
	dir := t.TempDir()
	env := sealOne(t, "x")
	path := plantBackup(t, dir, "tessera-backup-20261120.json", env)
	swap := plantBackup(t, dir, "swap.json", env)
	for _, p := range []string{path, swap} {
		if err := os.Chtimes(p, stampTime, stampTime); err != nil {
			t.Fatal(err)
		}
	}
	_, read, err := readBackupEnvelope(path)
	if err != nil {
		t.Fatal(err)
	}
	if err := os.Rename(swap, path); err != nil {
		t.Fatal(err)
	}
	if now := statOpen(t, path); now.Size() != read.Size() || !now.ModTime().Equal(read.ModTime()) {
		t.Fatal("the copy differs in more than its identity")
	}

	assertUnlink(t, path, read, unlinkChanged)
	assertExists(t, path)
}

func TestUnlinkKeepsANonRegularFile(t *testing.T) {
	dir := t.TempDir()
	target := filepath.Join(dir, "target.json")
	plantStamped(t, target, []byte("target"), stampTime)
	path := filepath.Join(dir, "tessera-backup-20261120.json")
	if err := os.Symlink(target, path); err != nil {
		t.Skipf("no symbolic links here: %v", err)
	}
	read, err := os.Lstat(path)
	if err != nil {
		t.Fatal(err)
	}

	assertUnlink(t, path, read, unlinkChanged)
	assertExists(t, path)
	assertExists(t, target)
}

func TestUnlinkCountsAVanishedFileAsAbsent(t *testing.T) {
	path := filepath.Join(t.TempDir(), "tessera-backup-20261120.json")
	read := plantStamped(t, path, []byte("before"), stampTime)
	if err := os.Remove(path); err != nil {
		t.Fatal(err)
	}

	assertUnlink(t, path, read, unlinkAbsent)
}

func TestUnlinkRemovesTheFileRead(t *testing.T) {
	path := filepath.Join(t.TempDir(), "tessera-backup-20261120.json")
	read := plantStamped(t, path, []byte("before"), stampTime)

	assertUnlink(t, path, read, unlinkRemoved)
	assertGone(t, path)
}
