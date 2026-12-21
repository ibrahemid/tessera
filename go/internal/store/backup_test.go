package store

import (
	"encoding/json"
	"errors"
	"fmt"
	"io/fs"
	"os"
	"path/filepath"
	"regexp"
	"runtime"
	"slices"
	"testing"
	"time"

	"github.com/ibrahemid/tessera/go/internal/account"
	"github.com/ibrahemid/tessera/go/internal/vault"
)

const (
	seWrap      = `{"type":"secure-enclave","se_key":"AAAA","nonce":"AAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAA","ct":"AAAA"}`
	unknownWrap = `{"type":"fido2","cred":"AAAA"}`
)

var passDay = time.Date(2026, 11, 20, 12, 0, 0, 0, time.UTC)

func rewrap(t *testing.T, env *vault.Envelope, keepPassphrase bool, extra ...string) *vault.Envelope {
	t.Helper()
	data, err := env.Marshal()
	if err != nil {
		t.Fatal(err)
	}
	var m map[string]json.RawMessage
	if err := json.Unmarshal(data, &m); err != nil {
		t.Fatal(err)
	}
	var wraps []json.RawMessage
	for _, w := range extra {
		wraps = append(wraps, json.RawMessage(w))
	}
	if keepPassphrase {
		var own []json.RawMessage
		if err := json.Unmarshal(m["wraps"], &own); err != nil {
			t.Fatal(err)
		}
		wraps = append(wraps, own...)
	}
	if m["wraps"], err = json.Marshal(wraps); err != nil {
		t.Fatal(err)
	}
	out, err := json.Marshal(m)
	if err != nil {
		t.Fatal(err)
	}
	e, err := vault.Unmarshal(out)
	if err != nil {
		t.Fatal(err)
	}
	return e
}

func wrapJSON(t *testing.T, env *vault.Envelope) string {
	t.Helper()
	data, err := env.Marshal()
	if err != nil {
		t.Fatal(err)
	}
	var m struct {
		Wraps []json.RawMessage `json:"wraps"`
	}
	if err := json.Unmarshal(data, &m); err != nil || len(m.Wraps) == 0 {
		t.Fatalf("wraps of the envelope: %v", err)
	}
	return string(m.Wraps[0])
}

func withIssuer(t *testing.T, env *vault.Envelope, issuer string) *vault.Envelope {
	t.Helper()
	data, err := env.Marshal()
	if err != nil {
		t.Fatal(err)
	}
	next, err := vault.Unmarshal(data)
	if err != nil {
		t.Fatal(err)
	}
	if err := next.UpdateAccounts("pw", []account.Account{
		{ID: issuer, Type: account.TOTP, Issuer: issuer, Account: "a", Secret: []byte("12345678901234567890"),
			Algorithm: "SHA1", Digits: 6, Period: 30},
	}); err != nil {
		t.Fatal(err)
	}
	return next
}

func plantBackup(t *testing.T, dir, name string, env *vault.Envelope) string {
	t.Helper()
	data, err := env.Marshal()
	if err != nil {
		t.Fatal(err)
	}
	path := filepath.Join(dir, name)
	if err := os.WriteFile(path, data, 0o600); err != nil {
		t.Fatal(err)
	}
	return path
}

func fingerprints(env *vault.Envelope) []string { return env.PassphraseWrapFingerprints() }

func touch(t *testing.T, path string) {
	t.Helper()
	if err := os.WriteFile(path, []byte("{}"), 0o600); err != nil {
		t.Fatal(err)
	}
}

func dirNames(t *testing.T, dir string) []string {
	t.Helper()
	entries, err := os.ReadDir(dir)
	if err != nil {
		t.Fatal(err)
	}
	var names []string
	for _, e := range entries {
		names = append(names, e.Name())
	}
	return names
}

func assertExists(t *testing.T, path string) {
	t.Helper()
	if _, err := os.Lstat(path); err != nil {
		t.Errorf("%s is gone: %v", filepath.Base(path), err)
	}
}

func assertGone(t *testing.T, path string) {
	t.Helper()
	if _, err := os.Lstat(path); !errors.Is(err, fs.ErrNotExist) {
		t.Errorf("%s is still there: %v", filepath.Base(path), err)
	}
}

func openIssuer(t *testing.T, path string) string {
	t.Helper()
	env, err := Load(path)
	if err != nil {
		t.Fatal(err)
	}
	accts, err := env.Open("pw")
	if err != nil {
		t.Fatalf("open %s: %v", path, err)
	}
	return accts[0].Issuer
}

func TestBackupNameIsTheUTCDay(t *testing.T) {
	cases := []struct {
		at   time.Time
		want string
	}{
		{time.Date(2026, 11, 20, 23, 30, 0, 0, time.FixedZone("west", -5*3600)), "tessera-backup-20261121.json"},
		{time.Date(2026, 11, 21, 8, 0, 0, 0, time.FixedZone("east", 14*3600)), "tessera-backup-20261120.json"},
		{time.Date(2026, 1, 2, 0, 0, 0, 0, time.UTC), "tessera-backup-20260102.json"},
	}
	for _, c := range cases {
		if got := BackupName(c.at); got != c.want {
			t.Errorf("BackupName(%v) = %s, want %s", c.at, got, c.want)
		}
	}
}

func TestBackupDateReadsOnlyExactNames(t *testing.T) {
	d, ok := BackupDate("tessera-backup-20261120.json")
	if !ok || !d.Equal(time.Date(2026, 11, 20, 0, 0, 0, 0, time.UTC)) {
		t.Errorf("BackupDate = %v, %v", d, ok)
	}
	for _, name := range []string{"tessera-backup-2026112.json", "tessera-backup-20261120.json.bak", "x-tessera-backup-20261120.json"} {
		if _, ok := BackupDate(name); ok {
			t.Errorf("BackupDate(%q) matched", name)
		}
	}
}

func TestWriteBackupStartsANewFileAtTheUTCDayBoundary(t *testing.T) {
	lowerArgon2(t)
	dir := t.TempDir()
	env := sealOne(t, "first")
	late := time.Date(2026, 11, 20, 23, 59, 59, 999_000_000, time.UTC)

	if _, err := WriteBackup(BackupRequest{Dir: dir, Env: env, At: late}); err != nil {
		t.Fatal(err)
	}
	next := late.Add(time.Millisecond).In(time.FixedZone("west", -8*3600))
	if _, err := WriteBackup(BackupRequest{Dir: dir, Env: withIssuer(t, env, "second"), At: next}); err != nil {
		t.Fatal(err)
	}
	want := []string{"tessera-backup-20261120.json", "tessera-backup-20261121.json"}
	if got := dirNames(t, dir); !slices.Equal(got, want) {
		t.Fatalf("files = %v, want %v", got, want)
	}
	if got := openIssuer(t, filepath.Join(dir, want[0])); got != "first" {
		t.Errorf("the earlier day holds %s", got)
	}
	if got := openIssuer(t, filepath.Join(dir, want[1])); got != "second" {
		t.Errorf("the later day holds %s", got)
	}
}

func TestWriteBackupKeepsOnlyPassphraseWraps(t *testing.T) {
	lowerArgon2(t)
	dir := t.TempDir()
	env := rewrap(t, sealOne(t, "x"), true, seWrap, unknownWrap)

	res, err := WriteBackup(BackupRequest{Dir: dir, Env: env, At: passDay})
	if err != nil {
		t.Fatal(err)
	}
	backup, err := Load(res.Path)
	if err != nil {
		t.Fatal(err)
	}
	if got := backup.WrapTypes(); !slices.Equal(got, []string{"passphrase"}) {
		t.Errorf("backup wraps = %v, want only the passphrase wrap", got)
	}
	if got := env.WrapTypes(); !slices.Equal(got, []string{"secure-enclave", "fido2", "passphrase"}) {
		t.Errorf("the written envelope changed: %v", got)
	}
	if got := openIssuer(t, res.Path); got != "x" {
		t.Errorf("backup holds %s", got)
	}
}

func TestCLIKeepsEveryPassphraseWrap(t *testing.T) {
	lowerArgon2(t)
	dir := t.TempDir()
	other := wrapJSON(t, sealOne(t, "other"))
	env := rewrap(t, sealOne(t, "x"), true, other, seWrap)
	want := fingerprints(env)
	if len(want) != 2 {
		t.Fatalf("fixture carries %d passphrase wraps, want 2", len(want))
	}

	res, err := WriteBackup(BackupRequest{Dir: dir, Env: env, At: passDay})
	if err != nil {
		t.Fatal(err)
	}
	backup, err := Load(res.Path)
	if err != nil {
		t.Fatal(err)
	}
	if got := backup.PassphraseWrapFingerprints(); !slices.Equal(got, want) {
		t.Errorf("backup passphrase wraps = %v, want %v", got, want)
	}
	if !slices.Equal(res.Written, want) {
		t.Errorf("Written = %v, want %v", res.Written, want)
	}
	if got := backup.WrapTypes(); !slices.Equal(got, []string{"passphrase", "passphrase"}) {
		t.Errorf("backup wraps = %v", got)
	}
}

func TestWriteBackupReportsTheDigestOfTheFullEnvelope(t *testing.T) {
	lowerArgon2(t)
	env := rewrap(t, sealOne(t, "x"), true, seWrap)
	want, err := VaultDigest(env)
	if err != nil {
		t.Fatal(err)
	}
	res, err := WriteBackup(BackupRequest{Dir: t.TempDir(), Env: env, At: passDay})
	if err != nil {
		t.Fatal(err)
	}
	if res.Digest != want || res.UndecidedFiles != -1 || res.CleanupCovered != nil {
		t.Errorf("result = %+v, want digest %s, no count and no cleanup", res, want)
	}
}

func TestWriteBackupRefusesAVaultWithoutAPassphraseWrap(t *testing.T) {
	lowerArgon2(t)
	dir := t.TempDir()
	env := rewrap(t, sealOne(t, "x"), false, seWrap)

	res, err := WriteBackup(BackupRequest{Dir: dir, Env: env, At: passDay})
	if !errors.Is(err, ErrBackupNeedsPassphrase) {
		t.Fatalf("WriteBackup = %v, want ErrBackupNeedsPassphrase", err)
	}
	if res == nil || res.Path != "" {
		t.Errorf("result = %+v, want a result with nothing written", res)
	}
	if got := dirNames(t, dir); len(got) != 0 {
		t.Errorf("files written: %v", got)
	}
}

func TestWriteBackupKeepsTheThirtyNewestExactMatches(t *testing.T) {
	lowerArgon2(t)
	dir := t.TempDir()
	env := sealOne(t, "x")
	start := time.Date(2026, 1, 1, 12, 0, 0, 0, time.UTC)
	var dated []string
	for i := range 35 {
		name := BackupName(start.AddDate(0, 0, i))
		dated = append(dated, name)
		plantBackup(t, dir, name, env)
	}
	others := []string{
		"tessera-backup-2025010.json",
		"tessera-backup-20250101.json.bak",
		"Tessera-backup-20250101.json",
		"tessera-backup-20250101.json~",
		"tessera-backup-2025010a.json",
		"notes.txt",
	}
	for _, name := range others {
		plantBackup(t, dir, name, env)
	}
	if err := os.Mkdir(filepath.Join(dir, "tessera-backup-20240101.json"), 0o700); err != nil {
		t.Fatal(err)
	}

	res, err := WriteBackup(BackupRequest{Dir: dir, Env: env, At: time.Date(2026, 3, 1, 9, 0, 0, 0, time.UTC)})
	if err != nil {
		t.Fatal(err)
	}
	var wantRemoved []string
	for _, name := range dated[:6] {
		wantRemoved = append(wantRemoved, filepath.Join(dir, name))
	}
	slices.Reverse(wantRemoved)
	if !slices.Equal(res.Removed, wantRemoved) {
		t.Errorf("removed = %v, want %v", res.Removed, wantRemoved)
	}
	names, err := ListBackups(dir)
	if err != nil {
		t.Fatal(err)
	}
	if len(names) != BackupRetention || names[0] != "tessera-backup-20260301.json" || names[len(names)-1] != dated[6] {
		t.Errorf("kept = %v", names)
	}
	for _, name := range append(others, "tessera-backup-20240101.json") {
		assertExists(t, filepath.Join(dir, name))
	}
}

func TestCheckBackupDirNamesTheProblem(t *testing.T) {
	dir := t.TempDir()
	file := filepath.Join(dir, "file")
	touch(t, file)
	cases := []struct {
		dir  string
		want BackupDirProblem
	}{
		{"backups", BackupDirRelative},
		{filepath.Join(dir, "missing"), BackupDirMissing},
		{file, BackupDirNotFolder},
	}
	for _, c := range cases {
		err := CheckBackupDir(c.dir)
		var dirErr *BackupDirError
		if !errors.As(err, &dirErr) || dirErr.Problem != c.want || dirErr.Dir != c.dir {
			t.Errorf("CheckBackupDir(%s) = %v, want problem %d", c.dir, err, c.want)
		}
	}
	if err := CheckBackupDir(dir); err != nil {
		t.Errorf("CheckBackupDir(%s) = %v", dir, err)
	}
}

func TestWriteBackupToAnUnusableFolderWritesNothing(t *testing.T) {
	lowerArgon2(t)
	dir := t.TempDir()
	missing := filepath.Join(dir, "missing")
	res, err := WriteBackup(BackupRequest{Dir: missing, Env: sealOne(t, "x"), At: passDay})
	var dirErr *BackupDirError
	if !errors.As(err, &dirErr) || dirErr.Problem != BackupDirMissing {
		t.Fatalf("WriteBackup = %v", err)
	}
	if res != nil {
		t.Errorf("result = %+v, want nil after a failed folder check", res)
	}
	assertGone(t, missing)
}

func TestWriteBackupFailureIsABackupWriteError(t *testing.T) {
	if runtime.GOOS == "windows" || os.Geteuid() == 0 {
		t.Skip("needs a folder the process cannot write")
	}
	lowerArgon2(t)
	dir := t.TempDir()
	if err := os.Chmod(dir, 0o500); err != nil {
		t.Fatal(err)
	}
	t.Cleanup(func() { _ = os.Chmod(dir, 0o700) })

	res, err := WriteBackup(BackupRequest{Dir: dir, Env: sealOne(t, "x"), At: passDay})
	var writeErr *BackupWriteError
	if !errors.As(err, &writeErr) || writeErr.Path != filepath.Join(dir, BackupName(passDay)) || !errors.Is(err, fs.ErrPermission) {
		t.Fatalf("WriteBackup = %v, want a *BackupWriteError for the day file", err)
	}
	if res == nil || res.Path != "" || res.Written != nil {
		t.Errorf("result = %+v, want nothing written", res)
	}
}

func TestBackupPruneErrorNamesEachFile(t *testing.T) {
	one := &BackupPruneError{Paths: []string{"/b/tessera-backup-20260101.json"}, Err: fs.ErrPermission}
	if got, want := one.Error(), fmt.Sprintf("store: could not delete the older backup /b/tessera-backup-20260101.json (%v); delete it by hand", fs.ErrPermission); got != want {
		t.Errorf("Error() = %q, want %q", got, want)
	}
	two := &BackupPruneError{Paths: []string{"/b/a", "/b/c"}, Err: fs.ErrPermission}
	if got, want := two.Error(), fmt.Sprintf("store: could not delete the older backups /b/a, /b/c (%v); delete them by hand", fs.ErrPermission); got != want {
		t.Errorf("Error() = %q, want %q", got, want)
	}
}

func TestBackupTempNameIsBackupSpecific(t *testing.T) {
	dir := t.TempDir()
	f, err := createTemp(dir, backupTempPrefix)
	if err != nil {
		t.Fatal(err)
	}
	name := filepath.Base(f.Name())
	if err := f.Close(); err != nil {
		t.Fatal(err)
	}
	if !regexp.MustCompile(`^\.tessera-backup-[0-9A-Za-z]+\.tmp$`).MatchString(name) {
		t.Errorf("backup temp name %s does not match .tessera-backup-<letters and digits>.tmp", name)
	}
	if regexp.MustCompile(`^\.tess-`).MatchString(name) {
		t.Errorf("backup temp name %s carries the vault temp prefix", name)
	}
}

func TestDirSyncFailureIsNotDurableSuccess(t *testing.T) {
	lowerArgon2(t)
	flushErr := errors.New("flush refused")
	sync := syncBackupDir
	syncBackupDir = func(string) error { return flushErr }
	t.Cleanup(func() { syncBackupDir = sync })

	dir := t.TempDir()
	env := sealOne(t, "x")
	var old []string
	for i := 1; i <= BackupRetention+1; i++ {
		old = append(old, plantBackup(t, dir, BackupName(passDay.AddDate(0, 0, -i)), env))
	}

	res, err := WriteBackup(BackupRequest{Dir: dir, Env: env, At: passDay})
	var notDurable *BackupNotDurableError
	if !errors.As(err, &notDurable) || !errors.Is(err, flushErr) || notDurable.Path != filepath.Join(dir, BackupName(passDay)) || notDurable.Dir != dir {
		t.Fatalf("WriteBackup = %v, want a *BackupNotDurableError for the day file", err)
	}
	if res == nil || !res.NotDurable || res.Path != notDurable.Path || !slices.Equal(res.Written, fingerprints(env)) {
		t.Fatalf("result = %+v, want a written day file marked not durable", res)
	}
	if got := openIssuer(t, res.Path); got != "x" {
		t.Errorf("the day file holds %s", got)
	}
	if want := []string{old[BackupRetention-1], old[BackupRetention]}; !slices.Equal(res.Removed, want) {
		t.Errorf("retention after a failed flush removed %v, want %v", res.Removed, want)
	}
}
