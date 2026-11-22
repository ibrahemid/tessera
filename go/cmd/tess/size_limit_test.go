package main

import (
	"bytes"
	"encoding/json"
	"errors"
	"fmt"
	"io/fs"
	"maps"
	"os"
	"path/filepath"
	"slices"
	"strings"
	"testing"
	"time"

	"github.com/ibrahemid/tessera/go/internal/account"
	"github.com/ibrahemid/tessera/go/internal/store"
)

func sealHandled(t *testing.T, path string, accts ...account.Account) {
	t.Helper()
	account.AssignHandles(accts)
	sealAt(t, path, "testpass123", accts)
}

func limitVaultSize(t *testing.T, n int64) {
	t.Helper()
	t.Cleanup(store.LimitSizeForTest(n))
}

func fileSize(t *testing.T, path string) int64 {
	t.Helper()
	info, err := os.Stat(path)
	if err != nil {
		t.Fatal(err)
	}
	return info.Size()
}

// compactVaultFile rewrites a vault file without whitespace, the way another
// writer may have encoded it, so that tess encodes the same envelope larger.
func compactVaultFile(t *testing.T, path string) {
	t.Helper()
	var b bytes.Buffer
	if err := json.Compact(&b, readFile(t, path)); err != nil {
		t.Fatal(err)
	}
	if err := os.WriteFile(path, b.Bytes(), 0o600); err != nil {
		t.Fatal(err)
	}
}

func readFile(t *testing.T, path string) []byte {
	t.Helper()
	data, err := os.ReadFile(path)
	if err != nil {
		t.Fatal(err)
	}
	return data
}

// isolateState gives the test its own backup record folder.
func isolateState(t *testing.T) string {
	t.Helper()
	dir := t.TempDir()
	t.Setenv("XDG_STATE_HOME", dir)
	return dir
}

// snapshotTree maps every file under the roots to its bytes, leaving out the
// lock files a command creates.
func snapshotTree(t *testing.T, roots ...string) map[string][]byte {
	t.Helper()
	snap := map[string][]byte{}
	for _, root := range roots {
		err := filepath.WalkDir(root, func(p string, d fs.DirEntry, err error) error {
			if err != nil || d.IsDir() || strings.HasSuffix(p, ".lock") {
				return err
			}
			data, err := os.ReadFile(p)
			snap[p] = data
			return err
		})
		if err != nil {
			t.Fatal(err)
		}
	}
	return snap
}

func assertTreeUnchanged(t *testing.T, before map[string][]byte, roots ...string) {
	t.Helper()
	after := snapshotTree(t, roots...)
	if !maps.EqualFunc(before, after, bytes.Equal) {
		t.Errorf("files changed: before %v, after %v", slices.Sorted(maps.Keys(before)), slices.Sorted(maps.Keys(after)))
		for p, data := range after {
			if old, ok := before[p]; ok && !bytes.Equal(old, data) {
				t.Errorf("%s changed", p)
			}
		}
	}
}

func assertWriteTooLarge(t *testing.T, err error, path string, limit int64) *store.WriteTooLargeError {
	t.Helper()
	var tooLarge *store.WriteTooLargeError
	if !errors.As(err, &tooLarge) {
		t.Fatalf("err = %v, want a *store.WriteTooLargeError", err)
	}
	if tooLarge.Path != path || tooLarge.Limit != limit || tooLarge.Size <= limit {
		t.Errorf("error = %+v, want path %s over the limit %d", tooLarge, path, limit)
	}
	return tooLarge
}

func tooLargeLine(e *store.WriteTooLargeError) string {
	return fmt.Sprintf("error: %s would be %d bytes, larger than the %d bytes Tessera can open; nothing was changed. Import fewer accounts, or empty the Trash with `tess trash empty`.\n", e.Path, e.Size, e.Limit)
}

func TestImportOverTheSizeLimitAddsNothing(t *testing.T) {
	path := withVault(t)
	state := isolateState(t)
	backups := t.TempDir()
	t.Setenv(backupDirEnv, backups)
	stubClock(t, time.Date(2026, 3, 5, 12, 0, 0, 0, time.UTC))
	initVault(t)
	if err := saveSession(t, []account.Account{handled("a", "GitHub", "me", "gh")}); err != nil {
		t.Fatal(err)
	}
	if !store.HasBackup(path) {
		t.Fatal("the setup left no <vault>.bak")
	}
	roots := []string{filepath.Dir(path), backups, state}
	before := snapshotTree(t, roots...)
	limit := fileSize(t, path)
	limitVaultSize(t, limit)
	src := writeImportFile(t)

	for _, args := range [][]string{{"import", src}, {"import", src, "--json"}} {
		stdout, stderr, err := runRootStreams(t, args...)
		tooLarge := assertWriteTooLarge(t, err, path, limit)
		if stdout != "" {
			t.Errorf("%v printed a report: %q", args, stdout)
		}
		if want := tooLargeLine(tooLarge); stderr != want {
			t.Errorf("%v stderr = %q, want %q", args, stderr, want)
		}
		assertTreeUnchanged(t, before, roots...)
	}
	if got := accountIDs(openVaultFile(t, path, "testpass123")); got != "a" {
		t.Errorf("vault holds %q, want only a", got)
	}
}

func TestImportUnderTheSizeLimitWrites(t *testing.T) {
	path := sealGitHubVault(t)
	isolateState(t)
	limitVaultSize(t, fileSize(t, path)+4096)

	if _, stderr, err := runRootStreams(t, "import", writeImportFile(t)); err != nil {
		t.Fatalf("import: %v\n%s", err, stderr)
	}
	if n := len(openVaultFile(t, path, "testpass123")); n != 2 {
		t.Errorf("vault holds %d accounts, want 2", n)
	}
}

func runMergeErr(t *testing.T, args ...string) (string, error) {
	t.Helper()
	_, stderr, err := runRootStreams(t, append([]string{"merge"}, args...)...)
	return stderr, err
}

func TestMergeOverTheSizeLimitChangesNeitherVault(t *testing.T) {
	target := withVault(t)
	state := isolateState(t)
	sealHandled(t, target, totp("a", "ACME", "x", 1))
	sealHandled(t, target, totp("a", "ACME", "x", 1))
	src := filepath.Join(t.TempDir(), "src.json")
	sealHandled(t, src, totp("b", "Beta", "y", 2), totp("c", "Gamma", "z", 3))
	roots := []string{filepath.Dir(target), filepath.Dir(src), state}
	before := snapshotTree(t, roots...)
	limit := max(fileSize(t, target), fileSize(t, src))
	limitVaultSize(t, limit)

	stderr, err := runMergeErr(t, src)
	if want := tooLargeLine(assertWriteTooLarge(t, err, target, limit)); stderr != want {
		t.Errorf("stderr = %q, want %q", stderr, want)
	}
	assertTreeUnchanged(t, before, roots...)
}

// padVaultFile adds a top-level member the format does not define, which a
// writer keeps, so the file stays larger than another vault with the same
// accounts.
func padVaultFile(t *testing.T, path string, n int) {
	t.Helper()
	var top map[string]json.RawMessage
	if err := json.Unmarshal(readFile(t, path), &top); err != nil {
		t.Fatal(err)
	}
	top["padding"] = json.RawMessage(`"` + strings.Repeat("p", n) + `"`)
	data, err := json.Marshal(top)
	if err != nil {
		t.Fatal(err)
	}
	if err := os.WriteFile(path, data, 0o600); err != nil {
		t.Fatal(err)
	}
}

func twoWayPair(t *testing.T) (target, src string) {
	t.Helper()
	target = withVault(t)
	sealHandled(t, target, totp("here", "Here", "h", 1))
	sealHandled(t, target, totp("here", "Here", "h", 1))
	src = filepath.Join(t.TempDir(), "src.json")
	sealHandled(t, src, totp("there", "There", "t", 1))
	padVaultFile(t, src, 4096)
	return target, src
}

func TestMergeTwoWayRefusedForTheSourceWritesNeitherVault(t *testing.T) {
	state := isolateState(t)
	target, src := twoWayPair(t)
	runMergeTwoWay(t, src)
	mergedHere, mergedThere := fileSize(t, target), fileSize(t, src)
	if mergedThere <= mergedHere+1 {
		t.Fatalf("merged sizes here %d, there %d: the source must end up larger", mergedHere, mergedThere)
	}

	target, src = twoWayPair(t)
	roots := []string{filepath.Dir(target), filepath.Dir(src), state}
	before := snapshotTree(t, roots...)
	limit := mergedThere - 1
	limitVaultSize(t, limit)

	stderr, err := runMergeErr(t, "--two-way", src)
	tooLarge := assertWriteTooLarge(t, err, src, limit)
	if tooLarge.Size != mergedThere {
		t.Errorf("size = %d, want %d", tooLarge.Size, mergedThere)
	}
	if want := tooLargeLine(tooLarge); stderr != want {
		t.Errorf("stderr = %q, want %q", stderr, want)
	}
	assertTreeUnchanged(t, before, roots...)
}

func TestExportFileOverTheSizeLimitWritesNoFile(t *testing.T) {
	path := withVault(t)
	sealHandled(t, path, totp("a", "ACME", "x", 1))
	compactVaultFile(t, path)
	limit := fileSize(t, path)
	limitVaultSize(t, limit)
	dir := t.TempDir()
	dst := filepath.Join(dir, "copy.json")

	_, stderr, err := runRootStreams(t, "export", "--file", dst)
	if want := tooLargeLine(assertWriteTooLarge(t, err, dst, limit)); stderr != want {
		t.Errorf("stderr = %q, want %q", stderr, want)
	}
	if entries, err := os.ReadDir(dir); err != nil || len(entries) != 0 {
		t.Errorf("export folder = %v (%v), want it empty", entries, err)
	}
}

func TestRestoreOverTheSizeLimitKeepsBothFiles(t *testing.T) {
	path := withVault(t)
	state := isolateState(t)
	sealHandled(t, path, totp("a", "ACME", "x", 1), totp("b", "ACME", "y", 2), totp("c", "ACME", "z", 3))
	sealHandled(t, path, totp("a", "ACME", "x", 1))
	compactVaultFile(t, store.BackupPath(path))
	roots := []string{filepath.Dir(path), state}
	before := snapshotTree(t, roots...)
	limit := fileSize(t, store.BackupPath(path))
	if fileSize(t, path) > limit {
		t.Fatal("the vault must be smaller than its compact .bak")
	}
	limitVaultSize(t, limit)

	_, stderr, err := runRootStreams(t, "vault", "restore", "--bak", "--yes")
	if want := tooLargeLine(assertWriteTooLarge(t, err, path, limit)); !strings.HasSuffix(stderr, want) {
		t.Errorf("stderr = %q, want it to end with %q", stderr, want)
	}
	assertTreeUnchanged(t, before, roots...)
}

func TestRekeyOverTheSizeLimitKeepsTheVaultAndItsBackups(t *testing.T) {
	path := withVault(t)
	state := isolateState(t)
	swapStores(t)
	sealHandled(t, path, totp("a", "ACME", "x", 1))
	sealHandled(t, path, totp("a", "ACME", "x", 1))
	backups := t.TempDir()
	t.Setenv(backupDirEnv, backups)
	copyVault(t, path, backups, "tessera-backup-20260301.json")
	compactVaultFile(t, path)
	roots := []string{filepath.Dir(path), backups, state}
	before := snapshotTree(t, roots...)
	limit := fileSize(t, path)
	limitVaultSize(t, limit)

	stdout, stderr, err := runRootStreams(t, "vault", "rekey")
	if want := tooLargeLine(assertWriteTooLarge(t, err, path, limit)); stderr != want {
		t.Errorf("stderr = %q, want %q", stderr, want)
	}
	if stdout != "" {
		t.Errorf("stdout = %q", stdout)
	}
	assertTreeUnchanged(t, before, roots...)
}

func TestVaultInitOverTheSizeLimitCreatesNothing(t *testing.T) {
	path := withVault(t)
	limitVaultSize(t, 64)

	_, stderr, err := runRootStreams(t, "vault", "init")
	if want := tooLargeLine(assertWriteTooLarge(t, err, path, 64)); stderr != want {
		t.Errorf("stderr = %q, want %q", stderr, want)
	}
	if entries, err := os.ReadDir(filepath.Dir(path)); err != nil || len(entries) != 0 {
		t.Errorf("vault folder = %v (%v), want it empty", entries, err)
	}
}

func TestBackupWarningForADayFileOverTheSizeLimit(t *testing.T) {
	err := &store.BackupWriteError{Path: "/b/tessera-backup-20260305.json", Err: &store.WriteTooLargeError{Path: "/b/tessera-backup-20260305.json", Size: 67108865, Limit: 67108864}}
	want := "no backup written to /b: /b/tessera-backup-20260305.json would be 67108865 bytes, larger than the 67108864 bytes Tessera can open"
	if got := backupWarning("/b", err); got != want {
		t.Errorf("warning = %q, want %q", got, want)
	}
}
