package main

import (
	"bytes"
	"crypto/sha256"
	"encoding/base32"
	"encoding/json"
	"fmt"
	"io/fs"
	"maps"
	"os"
	"path/filepath"
	"runtime"
	"slices"
	"strings"
	"testing"
	"time"

	"github.com/ibrahemid/tessera/go/internal/account"
	"github.com/ibrahemid/tessera/go/internal/store"
	"github.com/ibrahemid/tessera/go/internal/tui"
	"github.com/ibrahemid/tessera/go/internal/vault"
)

func noted(id, issuer, acct string, created int64) account.Account {
	a := totp(id, issuer, acct, created)
	a.Note = "desk drawer"
	return a
}

func storedVersion(t *testing.T, path string) int {
	t.Helper()
	env, err := store.Load(path)
	if err != nil {
		t.Fatalf("load %s: %v", path, err)
	}
	return env.Version
}

// noticeLines returns the notice lines in out.
func noticeLines(out string) []string {
	var notes []string
	for line := range strings.Lines(out) {
		if strings.HasPrefix(line, "note: ") {
			notes = append(notes, strings.TrimSuffix(line, "\n"))
		}
	}
	return notes
}

func wantNotes(paths ...string) []string {
	var notes []string
	for _, p := range paths {
		notes = append(notes, "note: "+versionNotice(p))
	}
	return notes
}

func TestWriteVaultNoticesOnlyARiseFromVersionOne(t *testing.T) {
	v1, err := vault.Seal([]account.Account{totp("a", "ACME", "x", 1)}, "testpass123")
	if err != nil {
		t.Fatal(err)
	}
	v2, err := vault.Seal([]account.Account{noted("a", "ACME", "x", 1)}, "testpass123")
	if err != nil {
		t.Fatal(err)
	}
	if v1.Version != 1 || v2.Version != 2 {
		t.Fatalf("sealed versions %d and %d, want 1 and 2", v1.Version, v2.Version)
	}
	cases := []struct {
		name  string
		setup func(t *testing.T, path string)
		write *vault.Envelope
		rises bool
	}{
		{"version 1 to 2", func(t *testing.T, path string) { sealVault(t, path, []account.Account{totp("a", "ACME", "x", 1)}) }, v2, true},
		{"a vault this write creates", func(*testing.T, string) {}, v2, false},
		{"version 2 to 2", func(t *testing.T, path string) { sealVault(t, path, []account.Account{noted("a", "ACME", "x", 1)}) }, v2, false},
		{"version 1 to 1", func(t *testing.T, path string) { sealVault(t, path, []account.Account{totp("a", "ACME", "x", 1)}) }, v1, false},
		{"version 2 to 1", func(t *testing.T, path string) { sealVault(t, path, []account.Account{noted("a", "ACME", "x", 1)}) }, v1, false},
		{"a file that does not parse", func(t *testing.T, path string) {
			if err := os.WriteFile(path, []byte("not a vault"), 0o600); err != nil {
				t.Fatal(err)
			}
		}, v2, false},
	}
	for _, c := range cases {
		t.Run(c.name, func(t *testing.T) {
			path := filepath.Join(t.TempDir(), "vault.json")
			c.setup(t, path)
			var got []string
			if err := writeVault(func(msg string) { got = append(got, msg) }, path, c.write); err != nil {
				t.Fatalf("write: %v", err)
			}
			var want []string
			if c.rises {
				want = []string{versionNotice(path)}
			}
			if !slices.Equal(got, want) {
				t.Fatalf("notices %q, want %q", got, want)
			}
			if v := storedVersion(t, path); v != c.write.Version {
				t.Fatalf("stored version %d, want %d", v, c.write.Version)
			}
		})
	}
}

func TestWriteVaultNoticeWaitsForTheSave(t *testing.T) {
	dir := t.TempDir()
	path := filepath.Join(dir, "vault.json")
	sealVault(t, path, []account.Account{totp("a", "ACME", "x", 1)})
	if err := os.Mkdir(path+".bak", 0o700); err != nil {
		t.Fatal(err)
	}
	if err := os.WriteFile(filepath.Join(path+".bak", "keep"), nil, 0o600); err != nil {
		t.Fatal(err)
	}
	v2, err := vault.Seal([]account.Account{noted("a", "ACME", "x", 1)}, "testpass123")
	if err != nil {
		t.Fatal(err)
	}
	called := false
	if err := writeVault(func(string) { called = true }, path, v2); err == nil {
		t.Fatal("the write should fail when the backup cannot be replaced")
	}
	if called {
		t.Fatal("a failed write printed the version notice")
	}
}

func TestVersionNoticePrintsOncePerRise(t *testing.T) {
	path := withVault(t)
	sealVault(t, path, []account.Account{totp("a", "ACME", "x", 1), totp("b", "GitHub", "dev", 2)})
	warnings := captureWarnings(t)
	steps := []struct {
		args    []string
		notice  bool
		version int
	}{
		{[]string{"list"}, false, 1},
		{[]string{"note", "ACME", "desk drawer"}, true, 2},
		{[]string{"note", "ACME", "top shelf"}, false, 2},
		{[]string{"order", "GitHub", "1"}, false, 2},
		{[]string{"note", "--clear", "ACME"}, false, 2},
		{[]string{"order", "--clear", "ACME"}, false, 2},
		{[]string{"order", "--clear", "GitHub"}, false, 1},
		{[]string{"order", "ACME", "2"}, true, 2},
		{[]string{"order", "--clear", "ACME"}, false, 2},
		{[]string{"order", "--clear", "GitHub"}, false, 1},
		{[]string{"rm", "--yes", "GitHub"}, true, 2},
		{[]string{"trash", "empty", "--yes"}, false, 1},
	}
	for _, s := range steps {
		warnings.Reset()
		stdout, stderr, err := runRootStreams(t, s.args...)
		if err != nil {
			t.Fatalf("%v: %v", s.args, err)
		}
		var want []string
		if s.notice {
			want = wantNotes(path)
		}
		if got := noticeLines(warnings.String() + stderr); !slices.Equal(got, want) {
			t.Fatalf("%v: notices %q, want %q", s.args, got, want)
		}
		if strings.Contains(stdout, "format version") {
			t.Fatalf("%v: the notice reached stdout: %q", s.args, stdout)
		}
		if v := storedVersion(t, path); v != s.version {
			t.Fatalf("%v: stored version %d, want %d", s.args, v, s.version)
		}
	}
}

func TestVersionNoticeKeepsImportJSONOnStdout(t *testing.T) {
	path := withVault(t)
	sealVault(t, path, []account.Account{totp("a", "ACME", "x", 1)})
	warnings := captureWarnings(t)
	src := filepath.Join(t.TempDir(), "aegis.json")
	const aegis = `{"version":1,"header":{"slots":null,"params":null},"db":{"version":3,"entries":[` +
		`{"type":"totp","uuid":"5f3a6e70-8f4a-4b8a-9c1e-1a2b3c4d5e6f","name":"me","issuer":"Noted","note":"desk drawer",` +
		`"info":{"secret":"JBSWY3DPEHPK3PXP","algo":"SHA1","digits":6,"period":30}}]}}`
	if err := os.WriteFile(src, []byte(aegis), 0o600); err != nil {
		t.Fatal(err)
	}
	stdout, stderr, err := runRootStreams(t, "import", src, "--json")
	if err != nil {
		t.Fatalf("import: %v\n%s", err, stderr)
	}
	var report struct {
		Added int `json:"added"`
	}
	if err := json.Unmarshal([]byte(stdout), &report); err != nil {
		t.Fatalf("stdout is not JSON: %v\n%s", err, stdout)
	}
	if report.Added != 1 {
		t.Fatalf("added %d, want 1", report.Added)
	}
	if got := noticeLines(warnings.String() + stderr); !slices.Equal(got, wantNotes(path)) {
		t.Fatalf("notices %q, want %q", got, wantNotes(path))
	}
	if v := storedVersion(t, path); v != 2 {
		t.Fatalf("stored version %d, want 2", v)
	}
}

func TestVersionNoticeOnEveryWriteCommand(t *testing.T) {
	cases := []struct {
		name  string
		setup func(t *testing.T, path string) []string
	}{
		{"restore", func(t *testing.T, path string) []string {
			sealVault(t, path, []account.Account{noted("a", "ACME", "x", 1)})
			sealVault(t, path, []account.Account{totp("a", "ACME", "x", 1)})
			return []string{"vault", "restore", "--bak", "--yes"}
		}},
		{"dedupe", func(t *testing.T, path string) []string {
			sealVault(t, path, []account.Account{totp("a", "ACME", "x", 1), totp("b", "ACME", "x", 2)})
			return []string{"dedupe", "--yes"}
		}},
		{"merge", func(t *testing.T, path string) []string {
			sealVault(t, path, []account.Account{totp("a", "ACME", "x", 1)})
			src := filepath.Join(t.TempDir(), "src.json")
			sealAt(t, src, "testpass123", []account.Account{noted("b", "Beta", "y", 2)})
			return []string{"merge", src}
		}},
		{"edit", func(t *testing.T, path string) []string {
			sealVault(t, path, []account.Account{totp("a", "ACME", "x", 1)})
			return []string{"rm", "--yes", "ACME"}
		}},
	}
	for _, c := range cases {
		t.Run(c.name, func(t *testing.T) {
			path := withVault(t)
			args := c.setup(t, path)
			if v := storedVersion(t, path); v != 1 {
				t.Fatalf("setup left version %d, want 1", v)
			}
			warnings := captureWarnings(t)
			stdout, stderr, err := runRootStreams(t, args...)
			if err != nil {
				t.Fatalf("%v: %v\n%s", args, err, stderr)
			}
			if got := noticeLines(warnings.String() + stderr); !slices.Equal(got, wantNotes(path)) {
				t.Fatalf("%v: notices %q, want %q", args, got, wantNotes(path))
			}
			if strings.Contains(stdout, "format version") {
				t.Fatalf("%v: the notice reached stdout: %q", args, stdout)
			}
			if v := storedVersion(t, path); v != 2 {
				t.Fatalf("%v: stored version %d, want 2", args, v)
			}
		})
	}
}

func TestTwoWayMergeNoticesTheSideThatRose(t *testing.T) {
	cases := []struct {
		name          string
		local, source []account.Account
		sourceRises   bool
	}{
		{"local", []account.Account{totp("a", "ACME", "x", 1)}, []account.Account{noted("b", "Beta", "y", 2)}, false},
		{"source", []account.Account{noted("a", "ACME", "x", 1)}, []account.Account{totp("b", "Beta", "y", 2)}, true},
	}
	for _, c := range cases {
		t.Run(c.name, func(t *testing.T) {
			target := withVault(t)
			sealAt(t, target, "testpass123", c.local)
			src := filepath.Join(t.TempDir(), "src.json")
			sealAt(t, src, "testpass123", c.source)
			resolved, err := resolveMergeSource(src)
			if err != nil {
				t.Fatal(err)
			}
			rising := target
			if c.sourceRises {
				rising = resolved
			}
			warnings := captureWarnings(t)
			out := runMergeTwoWay(t, src)
			if strings.Contains(out, "format version") {
				t.Fatalf("the notice reached stdout: %q", out)
			}
			if got := noticeLines(warnings.String()); !slices.Equal(got, wantNotes(rising)) {
				t.Fatalf("notices %q, want %q", got, wantNotes(rising))
			}
			for _, p := range []string{target, src} {
				if v := storedVersion(t, p); v != 2 {
					t.Fatalf("%s: stored version %d, want 2", p, v)
				}
			}
			warnings.Reset()
			runMergeTwoWay(t, src)
			if got := noticeLines(warnings.String()); got != nil {
				t.Fatalf("a second run printed %q", got)
			}
		})
	}
}

func TestWatchWriteHandsTheVersionNoticeToTheView(t *testing.T) {
	w, path := openTestWatch(t)
	warnings := captureWarnings(t)
	steps := []struct {
		change tui.Change
		notice string
	}{
		{tui.Change{Kind: tui.ChangeTrash, ID: "b"}, versionNotice(path)},
		{tui.Change{Kind: tui.ChangePin, ID: "a", Pinned: true}, ""},
		{tui.Change{Kind: tui.ChangeRestore, ID: "b"}, ""},
		{tui.Change{Kind: tui.ChangeTrash, ID: "b"}, versionNotice(path)},
	}
	for i, s := range steps {
		res, err := w.mutate(s.change)
		if err != nil {
			t.Fatalf("step %d: %v", i, err)
		}
		if res.Notice != s.notice {
			t.Fatalf("step %d: notice %q, want %q", i, res.Notice, s.notice)
		}
	}
	if warnings.Len() != 0 {
		t.Fatalf("the watch write printed to stderr: %q", warnings.String())
	}
	if w.s.notify != nil {
		t.Fatal("the view's notice hook outlived the write")
	}
}

var (
	backupDay1 = time.Date(2026, 3, 5, 12, 0, 0, 0, time.UTC)
	backupDay2 = backupDay1.AddDate(0, 0, 1)
	backupDay3 = backupDay1.AddDate(0, 0, 2)
)

// withBackups points the vault, $TESSERA_BACKUP_DIR and $XDG_STATE_HOME at
// temporary folders, removes every secret store, stops the clock on
// backupDay1 and returns the vault path and the backup folder.
func withBackups(t *testing.T) (string, string) {
	t.Helper()
	path := withVault(t)
	t.Setenv("XDG_STATE_HOME", t.TempDir())
	dir := t.TempDir()
	t.Setenv(backupDirEnv, dir)
	stubClock(t, backupDay1)
	swapStores(t)
	return path, dir
}

// withUndecidedBackups initializes a vault with backups on backupDay1, copies
// it to names in the backup folder, puts another vault at its path and adds
// an account on backupDay2, so the day file of backupDay1 and the copies wait
// for a decision. It returns the vault path, the backup folder, the paths of
// the waiting backups and what the add warned.
func withUndecidedBackups(t *testing.T, names ...string) (string, string, []string, string) {
	t.Helper()
	path, dir := withBackups(t)
	initVault(t)
	waiting := []string{dayFile(dir, backupDay1)}
	for _, name := range names {
		waiting = append(waiting, copyVault(t, path, dir, name))
	}
	putAnotherVault(t, path)
	stubClock(t, backupDay2)
	return path, dir, waiting, addAccount(t, "Beta")
}

func dayFile(dir string, at time.Time) string {
	return filepath.Join(dir, store.BackupName(at))
}

// addAccount runs tess add for a new account named issuer and returns what it
// printed to stderr and every warning of the save.
func addAccount(t *testing.T, issuer string) string {
	t.Helper()
	var warnings bytes.Buffer
	old := warnOut
	warnOut = &warnings
	defer func() { warnOut = old }()
	secret := base32.StdEncoding.WithPadding(base32.NoPadding).EncodeToString([]byte(issuer + "-secret-bytes"))
	_, stderr, err := runRootStreams(t, "add", "otpauth://totp/"+issuer+":me?secret="+secret+"&issuer="+issuer)
	if err != nil {
		t.Fatalf("add %s: %v\n%s", issuer, err, stderr)
	}
	return stderr + warnings.String()
}

// putAnotherVault copies a vault with its own key, sealed with the test
// passphrase, over the file at path.
func putAnotherVault(t *testing.T, path string) {
	t.Helper()
	other := filepath.Join(t.TempDir(), "other.json")
	sealAt(t, other, "testpass123", []account.Account{totp("o", "Other", "me", 1)})
	copyFile(t, other, path)
}

func copyFile(t *testing.T, src, dst string) {
	t.Helper()
	data, err := os.ReadFile(src)
	if err != nil {
		t.Fatal(err)
	}
	if err := os.WriteFile(dst, data, 0o600); err != nil {
		t.Fatal(err)
	}
}

func fileBytes(t *testing.T, path string) []byte {
	t.Helper()
	data, err := os.ReadFile(path)
	if err != nil {
		t.Fatal(err)
	}
	return data
}

// wrapsOf returns the passphrase wrap fingerprints of the vault file at path.
func wrapsOf(t *testing.T, path string) []string {
	t.Helper()
	env, err := store.Load(path)
	if err != nil {
		t.Fatal(err)
	}
	return env.PassphraseWrapFingerprints()
}

// dropWrap rewrites the vault file at path without its wrap at index i.
func dropWrap(t *testing.T, path string, i int) {
	t.Helper()
	env, err := store.Load(path)
	if err != nil {
		t.Fatal(err)
	}
	env.Wraps = slices.Delete(slices.Clone(env.Wraps), i, i+1)
	data, err := env.Marshal()
	if err != nil {
		t.Fatal(err)
	}
	if err := os.WriteFile(path, data, 0o600); err != nil {
		t.Fatal(err)
	}
}

// withCheapWraps runs fn while new passphrase wraps are sealed below the
// default cost.
func withCheapWraps(fn func()) {
	def := vault.DefaultArgon2
	vault.DefaultArgon2 = vault.Argon2Params{V: def.V, M: 8, T: 1, P: 1}
	defer func() { vault.DefaultArgon2 = def }()
	fn()
}

func backupRecord(t *testing.T, path string) store.BackupRecord {
	t.Helper()
	rec, ok := store.LoadBackupRecord(path)
	if !ok {
		t.Fatalf("no backup record for %s", path)
	}
	return rec
}

// treeState returns the mode, modification time and content digest of every
// entry under root.
func treeState(t *testing.T, root string) map[string]string {
	t.Helper()
	state := map[string]string{}
	err := filepath.WalkDir(root, func(p string, d fs.DirEntry, err error) error {
		if err != nil {
			return err
		}
		info, err := entryInfo(p, d)
		if err != nil {
			return err
		}
		entry := fmt.Sprintf("%v %d", info.Mode(), info.ModTime().UnixNano())
		if info.Mode().IsRegular() {
			data, err := os.ReadFile(p)
			if err != nil {
				return err
			}
			entry += fmt.Sprintf(" %x", sha256.Sum256(data))
		}
		state[p] = entry
		return nil
	})
	if err != nil {
		t.Fatal(err)
	}
	return state
}

// entryInfo stats a folder or file through an open handle: on Windows a
// directory listing reports the times the parent folder last recorded for an
// entry, which can trail the entry's own until something opens it.
func entryInfo(p string, d fs.DirEntry) (fs.FileInfo, error) {
	if !d.IsDir() && !d.Type().IsRegular() {
		return d.Info()
	}
	f, err := os.Open(p)
	if err != nil {
		return nil, err
	}
	defer f.Close()
	return f.Stat()
}

// assertFiles fails unless dir holds exactly the named files.
func assertFiles(t *testing.T, dir string, names ...string) {
	t.Helper()
	want := make([]string, len(names))
	for i, name := range names {
		want[i] = filepath.Base(name)
	}
	slices.Sort(want)
	if got := dirEntries(t, dir); !slices.Equal(got, want) {
		t.Errorf("%s holds %v, want %v", dir, got, want)
	}
}

func skipWithoutFolderPermissions(t *testing.T) {
	t.Helper()
	if runtime.GOOS == "windows" || os.Geteuid() == 0 {
		t.Skip("folder permissions do not stop writes here")
	}
}

// lockFolder makes dir read-only until the test ends.
func lockFolder(t *testing.T, dir string) {
	t.Helper()
	if err := os.Chmod(dir, 0o500); err != nil {
		t.Fatal(err)
	}
	t.Cleanup(func() { _ = os.Chmod(dir, 0o700) })
}

func undecidedWarning(n int, dir, path string) string {
	verb, them := "open", "them"
	if n == 1 {
		verb, them = "opens", "it"
	}
	return fmt.Sprintf("warning: %s in %s %s with a key this vault does not use: its key was changed elsewhere, or another vault file was put at %s; tess vault backup --delete-old-key deletes %s, --keep-old-key keeps %s\n",
		backupCount(n), dir, verb, path, them, them)
}

func TestBackupQuietOnSuccess(t *testing.T) {
	path, dir := withBackups(t)
	initVault(t)

	if got := addAccount(t, "Alpha"); got != "" {
		t.Errorf("a backed-up write warned: %q", got)
	}
	day := dayFile(dir, backupDay1)
	if got := openVaultFile(t, day, "testpass123"); len(got) != 1 {
		t.Errorf("the day file holds %d accounts, want 1", len(got))
	}
	assertFiles(t, dir, day)
	if rec := backupRecord(t, path); !slices.Equal(rec.BackedUp, wrapsOf(t, path)) {
		t.Errorf("record backed_up = %v, want the vault's wraps", rec.BackedUp)
	}
}

func TestBackupFailureWarnsWithFolder(t *testing.T) {
	skipWithoutFolderPermissions(t)
	_, dir := withBackups(t)
	initVault(t)
	lockFolder(t, dir)

	got := addAccount(t, "Alpha")
	prefix := "warning: no backup written to " + dir + ": "
	suffix := "; check the folder or change $TESSERA_BACKUP_DIR\n"
	if strings.Count(got, "\n") != 1 || !strings.HasPrefix(got, prefix) || !strings.HasSuffix(got, suffix) {
		t.Errorf("warnings = %q, want one line %q...%q", got, prefix, suffix)
	}
}

func TestCleanupFailureWarnsWithFolder(t *testing.T) {
	skipWithoutFolderPermissions(t)
	path, dir := withBackups(t)
	initVault(t)
	day := dayFile(dir, backupDay1)
	old := copyVault(t, path, dir, "tessera-backup-20260301.json")
	lockFolder(t, dir)

	_, stderr := rekeyVault(t)
	want := "warning: could not delete 2 backups in " + dir + " that open with a passphrase this vault no longer uses: " +
		day + ", " + old + "; delete them, or tess tries again at the next change\n"
	if !strings.Contains(stderr, want) {
		t.Errorf("stderr lacks %q:\n%s", want, stderr)
	}
	if !backupRecord(t, path).CleanupOwed {
		t.Fatal("a failed cleanup must stay owed")
	}

	if err := os.Chmod(dir, 0o700); err != nil {
		t.Fatal(err)
	}
	if got := addAccount(t, "Alpha"); got != "" {
		t.Errorf("the write after the folder returned warned: %q", got)
	}
	assertFiles(t, dir, day)
	if !bytes.Equal(vaultDEK(t, day, "testpass123"), vaultDEK(t, path, "testpass123")) {
		t.Error("the day file must hold the new key")
	}
	if backupRecord(t, path).CleanupOwed {
		t.Error("a cleanup that deleted every old-key file is still owed")
	}
}

func TestForeignDayFileWarnsWithFile(t *testing.T) {
	_, dir := withBackups(t)
	initVault(t)
	foreign := dayFile(dir, backupDay2)
	sealAt(t, foreign, "testpass123", nil)
	before := fileBytes(t, foreign)
	stubClock(t, backupDay2)

	want := "warning: no backup written: " + foreign + " is a backup of another vault; move or rename it\n"
	if got := addAccount(t, "Alpha"); got != want {
		t.Errorf("warnings = %q, want %q", got, want)
	}
	if !bytes.Equal(fileBytes(t, foreign), before) {
		t.Error("the backup of another vault was changed")
	}
}

func TestUnreadableDayFileWarnsWithCause(t *testing.T) {
	if runtime.GOOS == "windows" || os.Getuid() == 0 {
		t.Skip("file modes do not block reads here")
	}
	_, dir := withBackups(t)
	initVault(t)
	day := dayFile(dir, backupDay1)
	if err := os.Chmod(day, 0); err != nil {
		t.Fatal(err)
	}
	t.Cleanup(func() { os.Chmod(day, 0o600) })

	want := "warning: no backup written: could not read " + day + " (permission denied); make it readable, or move or rename it\n"
	if got := addAccount(t, "Alpha"); got != want {
		t.Errorf("warnings = %q, want %q", got, want)
	}
}

func TestUndecidedDayFileWarnsWithChoice(t *testing.T) {
	path, dir := withBackups(t)
	initVault(t)
	day := dayFile(dir, backupDay1)
	before := fileBytes(t, day)
	putAnotherVault(t, path)

	want := "warning: no backup written: " + day + " opens with a key this vault does not use; tess vault backup --delete-old-key deletes it, or move or rename it\n" +
		undecidedWarning(1, dir, path)
	if got := addAccount(t, "Alpha"); got != want {
		t.Errorf("warnings = %q, want %q", got, want)
	}
	if !bytes.Equal(fileBytes(t, day), before) {
		t.Error("the day file waiting for a decision was changed")
	}
}

func TestStateFailureWarnsWithStateFile(t *testing.T) {
	path, dir := withBackups(t)
	initVault(t)
	blocker := filepath.Join(t.TempDir(), "state")
	if err := os.WriteFile(blocker, nil, 0o600); err != nil {
		t.Fatal(err)
	}
	t.Setenv("XDG_STATE_HOME", blocker)
	statePath, err := store.BackupStatePath(path)
	if err != nil {
		t.Fatal(err)
	}

	got := addAccount(t, "Alpha")
	prefix := "warning: could not update the backup record " + statePath + " ("
	suffix := "); check that its folder is writable\n"
	if strings.Count(got, "\n") != 1 || !strings.HasPrefix(got, prefix) || !strings.HasSuffix(got, suffix) {
		t.Errorf("warnings = %q, want one line %q...%q", got, prefix, suffix)
	}
	if accts := openVaultFile(t, dayFile(dir, backupDay1), "testpass123"); len(accts) != 1 {
		t.Errorf("the day file holds %d accounts, want the write's 1", len(accts))
	}
}

func TestReadOnlyCommandsWriteNothing(t *testing.T) {
	path, dir := withBackups(t)
	initVault(t)
	copyVault(t, path, dir, "tessera-backup-20260301.json")
	withCheapWraps(func() {
		sealVault(t, path, []account.Account{totp("g", "Gamma", "me", 1)})
	})
	state := os.Getenv("XDG_STATE_HOME")
	backups, records := treeState(t, dir), treeState(t, state)
	warnings := captureWarnings(t)

	for _, args := range [][]string{{"list"}, {"code", "Gamma"}, {"vault", "status"}, {"vault", "status", "--json"}} {
		if _, stderr, err := runRootStreams(t, args...); err != nil || stderr != "" {
			t.Fatalf("%v: %v\n%s", args, err, stderr)
		}
	}
	if got := passphraseCost(t, path); got.M != vault.DefaultArgon2.M {
		t.Fatalf("setup: no command upgraded the wrap, m = %d", got.M)
	}
	if warnings.Len() != 0 {
		t.Errorf("warnings: %s", warnings)
	}
	if got := treeState(t, dir); !maps.Equal(got, backups) {
		t.Errorf("a read-only command changed the backup folder:\n got %v\nwant %v", got, backups)
	}
	if got := treeState(t, state); !maps.Equal(got, records) {
		t.Errorf("a read-only command changed the state folder:\n got %v\nwant %v", got, records)
	}
}

func TestWriteCommandBacksUpChangedVault(t *testing.T) {
	path, dir := withBackups(t)
	initVault(t)
	env, err := store.Load(path)
	if err != nil {
		t.Fatal(err)
	}
	dek := vaultDEK(t, path, "testpass123")
	if err := env.UpdateAccountsWithDEK(dek, []account.Account{totp("x", "Outside", "me", 1)}); err != nil {
		t.Fatal(err)
	}
	if err := store.Save(path, env); err != nil {
		t.Fatal(err)
	}

	if got := addAccount(t, "Alpha"); got != "" {
		t.Errorf("warnings: %q", got)
	}
	var issuers []string
	for _, a := range openVaultFile(t, dayFile(dir, backupDay1), "testpass123") {
		issuers = append(issuers, a.Issuer)
	}
	slices.Sort(issuers)
	if !slices.Equal(issuers, []string{"Alpha", "Outside"}) {
		t.Errorf("the day file holds %v, want the outside change and the write", issuers)
	}
	written, err := store.Load(path)
	if err != nil {
		t.Fatal(err)
	}
	want, err := store.VaultDigest(written)
	if err != nil {
		t.Fatal(err)
	}
	if got := backupRecord(t, path).VaultSHA256; got != want {
		t.Errorf("record vault_sha256 = %s, want the written vault's %s", got, want)
	}
}

func TestReplacedVaultDeletesNothing(t *testing.T) {
	path, dir, waiting, warned := withUndecidedBackups(t, "tessera-backup-20260301.json", "tessera-backup-20260302.json")

	if want := undecidedWarning(3, dir, path); warned != want {
		t.Errorf("warnings = %q, want %q", warned, want)
	}
	assertFiles(t, dir, append(waiting, dayFile(dir, backupDay2))...)
	want := "Old key:  3 backups in " + dir + " (tess vault backup --delete-old-key or --keep-old-key)"
	if lines := statusLines(t); !slices.Contains(lines, want) {
		t.Errorf("status lacks %q:\n%s", want, strings.Join(lines, "\n"))
	}
	if got := statusOldKeyBackups(t); got != 3 {
		t.Errorf("status --json old_key_backups = %d, want 3", got)
	}
}

func TestHandEditedVaultDeletesNothing(t *testing.T) {
	path, dir := withBackups(t)
	initVault(t)
	addPassphraseWrap(t, path, "second-pass")
	if got := addAccount(t, "Alpha"); got != "" {
		t.Fatalf("warnings: %q", got)
	}
	both := wrapsOf(t, path)
	older := copyVault(t, path, dir, "tessera-backup-20260301.json")
	secondOnly := copyVault(t, path, dir, "tessera-backup-20260302.json")
	dropWrap(t, secondOnly, 0)
	dropWrap(t, path, 1)

	if got := addAccount(t, "Beta"); got != "" {
		t.Errorf("a wrap removed by hand must not warn: %q", got)
	}
	assertFiles(t, dir, older, secondOnly, dayFile(dir, backupDay1))
	rec := backupRecord(t, path)
	if !slices.Equal(rec.Superseded, both[1:]) || len(rec.Undecided) != 0 || len(rec.Retired) != 0 {
		t.Errorf("record = %+v, want the removed wrap superseded", rec)
	}
}

func TestRestoreElsewhereDeletesNothing(t *testing.T) {
	path, dir := withBackups(t)
	initVault(t)
	earlier := copyVault(t, path, t.TempDir(), "vault.json")
	stubClock(t, backupDay2)
	if stdout, _ := rekeyVault(t); !strings.Contains(stdout, "Deleted 1 older backup in "+dir) {
		t.Fatalf("setup: the rotation did not delete the old-key day file:\n%s", stdout)
	}
	newer := dayFile(dir, backupDay2)
	before := fileBytes(t, newer)
	copyFile(t, earlier, path)
	stubClock(t, backupDay3)

	if got, want := addAccount(t, "Alpha"), undecidedWarning(1, dir, path); got != want {
		t.Errorf("warnings = %q, want %q", got, want)
	}
	assertFiles(t, dir, newer, dayFile(dir, backupDay3))
	if !bytes.Equal(fileBytes(t, newer), before) {
		t.Error("the backup under the newer key was changed")
	}
}

func TestRotationElsewhereAsksBeforeDeleting(t *testing.T) {
	path, dir := withBackups(t)
	initVault(t)
	first := wrapsOf(t, path)
	older := copyVault(t, path, dir, "tessera-backup-20260301.json")
	env, err := store.Load(path)
	if err != nil {
		t.Fatal(err)
	}
	accts, err := env.Open("testpass123")
	if err != nil {
		t.Fatal(err)
	}
	if _, _, err := env.Rotate("testpass123", accts); err != nil {
		t.Fatal(err)
	}
	if err := store.Save(path, env); err != nil {
		t.Fatal(err)
	}
	stubClock(t, backupDay2)

	if got, want := addAccount(t, "Alpha"), undecidedWarning(2, dir, path); got != want {
		t.Errorf("warnings = %q, want %q", got, want)
	}
	assertFiles(t, dir, older, dayFile(dir, backupDay1), dayFile(dir, backupDay2))
	if rec := backupRecord(t, path); !slices.Equal(rec.Undecided, first) {
		t.Errorf("undecided = %v, want the old key's wrap %v", rec.Undecided, first)
	}
}

func TestUndecidedWarnedOnce(t *testing.T) {
	path, dir, _, warned := withUndecidedBackups(t, "tessera-backup-20260301.json")
	if want := undecidedWarning(2, dir, path); warned != want {
		t.Fatalf("first write warned %q, want %q", warned, want)
	}

	if got := addAccount(t, "Gamma"); got != "" {
		t.Errorf("the second write repeated the warning: %q", got)
	}
	for run := 1; run <= 2; run++ {
		_, stderr, err := runRootStreams(t, "vault", "backup")
		if err != nil {
			t.Fatalf("backup: %v\n%s", err, stderr)
		}
		if stderr != warned {
			t.Errorf("tess vault backup run %d warned %q, want %q", run, stderr, warned)
		}
	}
	if got := addAccount(t, "Delta"); got != "" {
		t.Errorf("a write after tess vault backup warned: %q", got)
	}
}

const stalePassphraseWarning = "warning: $TESSERA_PASSPHRASE still holds the old passphrase; set it to the new one\n"

// changePassphrase runs tess vault passwd with next as the new passphrase,
// points $TESSERA_PASSPHRASE at it and returns stdout and stderr without the
// warning that the variable held the old one.
func changePassphrase(t *testing.T, next string) (string, string) {
	t.Helper()
	swapStores(t)
	t.Setenv("TESSERA_NEW_PASSPHRASE", next)
	stdout, stderr, err := runRootStreams(t, "vault", "passwd")
	if err != nil {
		t.Fatalf("passwd: %v\n%s", err, stderr)
	}
	t.Setenv("TESSERA_PASSPHRASE", next)
	return stdout, strings.Replace(stderr, stalePassphraseWarning, "", 1)
}

// rekeyVault runs tess vault rekey and returns stdout and stderr.
func rekeyVault(t *testing.T) (string, string) {
	t.Helper()
	swapStores(t)
	stdout, stderr, err := runRootStreams(t, "vault", "rekey")
	if err != nil {
		t.Fatalf("rekey: %v\n%s", err, stderr)
	}
	return stdout, stderr
}

func statusOldKeyBackups(t *testing.T) int {
	t.Helper()
	stdout, err := runRoot(t, "vault", "status", "--json")
	if err != nil {
		t.Fatalf("status --json: %v", err)
	}
	var st struct {
		OldKeyBackups int `json:"old_key_backups"`
	}
	if err := json.Unmarshal([]byte(stdout), &st); err != nil {
		t.Fatalf("status --json: %v\n%s", err, stdout)
	}
	return st.OldKeyBackups
}
