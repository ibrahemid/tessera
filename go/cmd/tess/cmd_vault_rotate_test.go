package main

import (
	"bytes"
	"encoding/base64"
	"encoding/json"
	"errors"
	"fmt"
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
	"github.com/ibrahemid/tessera/go/internal/vault"
	"github.com/spf13/cobra"
)

func resaveVault(t *testing.T, path string) {
	t.Helper()
	env, err := store.Load(path)
	if err != nil {
		t.Fatal(err)
	}
	if err := store.Save(path, env); err != nil {
		t.Fatal(err)
	}
	if !store.HasBackup(path) {
		t.Fatal("a second save must leave the .bak file")
	}
}

func addWraps(t *testing.T, path string, wraps ...map[string]string) {
	t.Helper()
	data, err := os.ReadFile(path)
	if err != nil {
		t.Fatal(err)
	}
	var doc map[string]json.RawMessage
	if err := json.Unmarshal(data, &doc); err != nil {
		t.Fatal(err)
	}
	var list []json.RawMessage
	if err := json.Unmarshal(doc["wraps"], &list); err != nil {
		t.Fatal(err)
	}
	for _, w := range wraps {
		b, err := json.Marshal(w)
		if err != nil {
			t.Fatal(err)
		}
		list = append(list, b)
	}
	if doc["wraps"], err = json.Marshal(list); err != nil {
		t.Fatal(err)
	}
	if data, err = json.Marshal(doc); err != nil {
		t.Fatal(err)
	}
	if err := os.WriteFile(path, data, 0o600); err != nil {
		t.Fatal(err)
	}
}

func touchIDWrap() map[string]string {
	b64 := func(b byte, n int) string { return base64.StdEncoding.EncodeToString(bytes.Repeat([]byte{b}, n)) }
	return map[string]string{"type": "secure-enclave", "kdf": "se-keychain-v1", "se_key": b64(9, 16), "nonce": b64(3, 24), "ct": b64(4, 48)}
}

func vaultDEK(t *testing.T, path, pass string) []byte {
	t.Helper()
	env, err := store.Load(path)
	if err != nil {
		t.Fatal(err)
	}
	dek, err := env.UnwrapDEK(pass)
	if err != nil {
		t.Fatalf("unwrap %s: %v", path, err)
	}
	return dek
}

func TestVaultPasswdDeletesTheBakAndReplacesTheStoredPassphrase(t *testing.T) {
	path := withVault(t)
	initVault(t)
	resaveVault(t, path)
	fake := secretService()
	fake.Put(path, "testpass123")
	swapStores(t, fake)
	t.Setenv("TESSERA_NEW_PASSPHRASE", "brand-new-pass")

	stdout, stderr, err := runRootStreams(t, "vault", "passwd")
	if err != nil {
		t.Fatalf("passwd: %v\n%s", err, stderr)
	}
	if store.HasBackup(path) {
		t.Error("<vault>.bak opens with the old key and must be deleted")
	}
	if got, ok := fake.Secret(path); !ok || got != "brand-new-pass" {
		t.Errorf("stored passphrase = %q, %v; want the new one", got, ok)
	}
	openVaultFile(t, path, "brand-new-pass")
	for _, want := range []string{"Passphrase changed", "Replaced the passphrase stored in the Secret Service"} {
		if !strings.Contains(stdout, want) {
			t.Errorf("stdout lacks %q:\n%s", want, stdout)
		}
	}
	if !strings.Contains(stderr, "$TESSERA_PASSPHRASE still holds the old passphrase") {
		t.Errorf("stderr must say the variable is stale:\n%s", stderr)
	}
}

func TestVaultPasswdClearsTheKernelKeyringEntry(t *testing.T) {
	path := withVault(t)
	initVault(t)
	keyring := kernelKeyring()
	keyring.Put(path, "testpass123")
	swapStores(t, keyring)
	t.Setenv("TESSERA_NEW_PASSPHRASE", "brand-new-pass")

	stdout, _, err := runRootStreams(t, "vault", "passwd")
	if err != nil {
		t.Fatalf("passwd: %v", err)
	}
	if _, ok := keyring.Secret(path); ok {
		t.Error("the kernel keyring must not keep the old passphrase")
	}
	if !strings.Contains(stdout, "Removed the old passphrase from the kernel keyring; run `tess vault remember`") {
		t.Errorf("stdout must say how to store the new passphrase:\n%s", stdout)
	}
}

func TestVaultPasswdWarnsAboutALockedStore(t *testing.T) {
	path := withVault(t)
	initVault(t)
	fake := secretService()
	fake.Put(path, "testpass123")
	fake.Lock(path)
	swapStores(t, fake)
	t.Setenv("TESSERA_NEW_PASSPHRASE", "brand-new-pass")

	_, stderr, err := runRootStreams(t, "vault", "passwd")
	if err != nil {
		t.Fatalf("passwd: %v", err)
	}
	if !strings.Contains(stderr, "the Secret Service is locked") || !strings.Contains(stderr, "tess vault remember") {
		t.Errorf("stderr must name the locked store and the fix:\n%s", stderr)
	}
}

func TestVaultPasswdReportsTheRemovedUnlocks(t *testing.T) {
	path := withVault(t)
	initVault(t)
	addWraps(t, path, touchIDWrap(), map[string]string{"type": "fido2"})
	swapStores(t)
	t.Setenv("TESSERA_NEW_PASSPHRASE", "brand-new-pass")

	stdout, _, err := runRootStreams(t, "vault", "passwd")
	if err != nil {
		t.Fatalf("passwd: %v", err)
	}
	for _, want := range []string{
		"Removed the Touch ID unlock of the Tessera app; the app adds it back the next time you unlock it with the passphrase",
		"Removed the fido2 unlock; add it again from the app that created it",
	} {
		if !strings.Contains(stdout, want) {
			t.Errorf("stdout lacks %q:\n%s", want, stdout)
		}
	}
	env, err := store.Load(path)
	if err != nil {
		t.Fatal(err)
	}
	if got := env.WrapTypes(); !slices.Equal(got, []string{"passphrase"}) {
		t.Errorf("wraps after passwd = %v", got)
	}
}

func TestVaultRekeyKeepsThePassphraseAndReplacesTheKey(t *testing.T) {
	path := withVault(t)
	sealVault(t, path, []account.Account{totp("a", "ACME", "x", 1)})
	resaveVault(t, path)
	oldDEK := vaultDEK(t, path, "testpass123")
	fake := secretService()
	fake.Put(path, "testpass123")
	swapStores(t, fake)

	stdout, _, err := runRootStreams(t, "vault", "rekey")
	if err != nil {
		t.Fatalf("rekey: %v", err)
	}
	if bytes.Equal(vaultDEK(t, path, "testpass123"), oldDEK) {
		t.Error("rekey must replace the vault key")
	}
	if got := openVaultFile(t, path, "testpass123"); len(got) != 1 || got[0].ID != "a" {
		t.Errorf("accounts after rekey = %+v", got)
	}
	if store.HasBackup(path) {
		t.Error("<vault>.bak opens with the old key and must be deleted")
	}
	if got, _ := fake.Secret(path); got != "testpass123" {
		t.Errorf("rekey must leave the stored passphrase alone, got %q", got)
	}
	if !strings.Contains(stdout, "Vault key replaced") {
		t.Errorf("stdout = %q", stdout)
	}
}

func TestVaultRekeyKeepsOnlyTodaysBackup(t *testing.T) {
	path := withVault(t)
	initVault(t)
	swapStores(t)
	dir := t.TempDir()
	t.Setenv(backupDirEnv, dir)
	stubClock(t, time.Date(2026, 3, 5, 12, 0, 0, 0, time.UTC))
	for _, name := range []string{"tessera-backup-20260301.json", "tessera-backup-20260302.json", "tessera-backup-20260303.json.old"} {
		copyVault(t, path, dir, name)
	}
	if err := os.WriteFile(filepath.Join(dir, "notes.txt"), []byte("{}"), 0o600); err != nil {
		t.Fatal(err)
	}
	sealAt(t, filepath.Join(dir, "tessera-backup-20260304.json"), "testpass123", nil)

	stdout, stderr, err := runRootStreams(t, "vault", "rekey")
	if err != nil {
		t.Fatalf("rekey: %v\n%s", err, stderr)
	}
	entries, err := os.ReadDir(dir)
	if err != nil {
		t.Fatal(err)
	}
	var names []string
	for _, e := range entries {
		names = append(names, e.Name())
	}
	want := []string{"notes.txt", "tessera-backup-20260303.json.old", "tessera-backup-20260304.json", "tessera-backup-20260305.json"}
	if !slices.Equal(names, want) {
		t.Errorf("backup folder = %v, want %v", names, want)
	}
	day := filepath.Join(dir, "tessera-backup-20260305.json")
	if !bytes.Equal(vaultDEK(t, day, "testpass123"), vaultDEK(t, path, "testpass123")) {
		t.Error("today's backup must hold the new key")
	}
	if !strings.Contains(stdout, "Deleted 2 older backups in "+dir+" that opened with the old key") {
		t.Errorf("stdout = %q", stdout)
	}
}

func TestVaultRotationStopsWhenTheVaultGotANewKey(t *testing.T) {
	path := withVault(t)
	initVault(t)
	other := filepath.Join(t.TempDir(), "other.json")
	sealAt(t, other, "testpass123", nil)
	staleDEK := vaultDEK(t, other, "testpass123")
	before, err := os.ReadFile(path)
	if err != nil {
		t.Fatal(err)
	}

	_, _, err = rotateLocked(&cobra.Command{}, path, staleDEK, "testpass123", "brand-new-pass")
	var changed *vaultChangedError
	if !errors.As(err, &changed) {
		t.Fatalf("err = %v, want a vaultChangedError", err)
	}
	if !strings.Contains(userMessage(err), "run the command again") {
		t.Errorf("message = %q", userMessage(err))
	}
	after, err := os.ReadFile(path)
	if err != nil {
		t.Fatal(err)
	}
	if !bytes.Equal(before, after) {
		t.Error("a stale key must leave the vault untouched")
	}
}

func TestVaultPasswdNamesTheBakOnAWrongPassphrase(t *testing.T) {
	path := withVault(t)
	initVault(t)
	resaveVault(t, path)
	t.Setenv("TESSERA_PASSPHRASE", "wrong-passphrase")
	t.Setenv("TESSERA_NEW_PASSPHRASE", "brand-new-pass")

	_, stderr, err := runRootStreams(t, "vault", "passwd")
	if !errors.Is(err, vault.ErrWrongPassphrase) {
		t.Fatalf("err = %v", err)
	}
	if !strings.Contains(stderr, store.BackupPath(path)) || !strings.Contains(stderr, "tess vault restore --bak --vault "+quoteArg(path)) {
		t.Errorf("stderr must name the .bak and the restore command:\n%s", stderr)
	}
	if !store.HasBackup(path) {
		t.Error("a failed passwd must keep the .bak")
	}
}

func TestOwnRotationDeletesOldKeyFiles(t *testing.T) {
	path, dir := withBackups(t)
	initVault(t)
	day := dayFile(dir, backupDay1)
	copyVault(t, path, dir, "tessera-backup-20260301.json")
	copyVault(t, path, dir, "tessera-backup-20260302.json")
	foreign := filepath.Join(dir, "tessera-backup-20260304.json")
	sealAt(t, foreign, "testpass123", nil)
	notes := filepath.Join(dir, "notes.txt")
	if err := os.WriteFile(notes, []byte("{}"), 0o600); err != nil {
		t.Fatal(err)
	}

	stdout, stderr := changePassphrase(t, "brand-new-pass")
	if want := "Deleted 2 older backups in " + dir + " that opened with the old key"; !strings.Contains(stdout, want) {
		t.Errorf("stdout lacks %q:\n%s", want, stdout)
	}
	if stderr != "" {
		t.Errorf("stderr = %q", stderr)
	}
	assertFiles(t, dir, day, foreign, notes)
	if !bytes.Equal(vaultDEK(t, day, "brand-new-pass"), vaultDEK(t, path, "brand-new-pass")) {
		t.Error("today's backup must hold the new key")
	}
}

func TestFirstRotationWithoutRecordDeletesOldKeyFiles(t *testing.T) {
	path, dir := withBackups(t)
	t.Setenv(backupDirEnv, "")
	initVault(t)
	if _, ok := store.LoadBackupRecord(path); ok {
		t.Fatal("setup: a vault without backups has a record")
	}
	t.Setenv(backupDirEnv, dir)
	copyVault(t, path, dir, "tessera-backup-20260301.json")
	copyVault(t, path, dir, "tessera-backup-20260302.json")

	stdout, _ := changePassphrase(t, "brand-new-pass")
	if want := "Deleted 2 older backups in " + dir + " that opened with the old key"; !strings.Contains(stdout, want) {
		t.Errorf("stdout lacks %q:\n%s", want, stdout)
	}
	assertFiles(t, dir, dayFile(dir, backupDay1))
}

func TestOwnCostUpgradeDeletesNothing(t *testing.T) {
	path, dir := withBackups(t)
	withCheapWraps(func() { initVault(t) })
	cheap := wrapsOf(t, path)
	older := copyVault(t, path, dir, "tessera-backup-20260301.json")
	old := copyVault(t, path, dir, "tessera-backup-20260302.json")

	if _, err := runRoot(t, "list"); err != nil {
		t.Fatalf("list: %v", err)
	}
	if slices.Equal(wrapsOf(t, path), cheap) {
		t.Fatal("setup: list did not upgrade the wrap")
	}
	if got := addAccount(t, "Alpha"); got != "" {
		t.Errorf("warnings: %q", got)
	}
	assertFiles(t, dir, older, old, dayFile(dir, backupDay1))
	if rec := backupRecord(t, path); !slices.Equal(rec.Superseded, cheap) || len(rec.Retired) != 0 || len(rec.Undecided) != 0 {
		t.Errorf("record = %+v, want the cheap wrap superseded", rec)
	}
}

// withSecondWrapOnly sets up a vault whose second passphrase was removed by
// hand after a backup carried both, and a backup that carries only the second
// one. It returns the vault path, the backup folder and that backup.
func withSecondWrapOnly(t *testing.T) (string, string, string) {
	t.Helper()
	path, dir := withBackups(t)
	initVault(t)
	addPassphraseWrap(t, path, "second-pass")
	if got := addAccount(t, "Alpha"); got != "" {
		t.Fatalf("warnings: %q", got)
	}
	secondOnly := copyVault(t, path, dir, "tessera-backup-20260301.json")
	dropWrap(t, secondOnly, 0)
	dropWrap(t, path, 1)
	return path, dir, secondOnly
}

func TestOwnRotationDeletesSupersededOnlyFiles(t *testing.T) {
	path, dir, secondOnly := withSecondWrapOnly(t)
	if got := addAccount(t, "Beta"); got != "" {
		t.Fatalf("warnings: %q", got)
	}
	if rec := backupRecord(t, path); len(rec.Superseded) != 1 {
		t.Fatalf("setup: superseded = %v", rec.Superseded)
	}

	stdout, _ := changePassphrase(t, "brand-new-pass")
	if want := "Deleted 1 older backup in " + dir + " that opened with the old key"; !strings.Contains(stdout, want) {
		t.Errorf("stdout lacks %q:\n%s", want, stdout)
	}
	if _, err := os.Stat(secondOnly); !errors.Is(err, os.ErrNotExist) {
		t.Errorf("the backup under the superseded passphrase is still there: %v", err)
	}
	assertFiles(t, dir, dayFile(dir, backupDay1))
}

func TestOwnRotationKeepsUndecidedFiles(t *testing.T) {
	_, dir, waiting, _ := withUndecidedBackups(t, "tessera-backup-20260301.json", "tessera-backup-20260302.json")

	stdout, stderr := changePassphrase(t, "brand-new-pass")
	if strings.Contains(stdout, "Deleted") || stderr != "" {
		t.Errorf("stdout = %q, stderr = %q", stdout, stderr)
	}
	assertFiles(t, dir, append(waiting, dayFile(dir, backupDay2))...)
	if got := statusOldKeyBackups(t); got != 3 {
		t.Errorf("status --json old_key_backups = %d, want 3", got)
	}
}

func TestRotationTestRetiresUnverifiedThatOpen(t *testing.T) {
	path, dir, secondOnly := withSecondWrapOnly(t)

	stdout, stderr := changePassphrase(t, "brand-new-pass")
	if want := "Deleted 1 older backup in " + dir + " that opened with the old key"; !strings.Contains(stdout, want) {
		t.Errorf("stdout lacks %q:\n%s", want, stdout)
	}
	if stderr != "" {
		t.Errorf("stderr = %q", stderr)
	}
	if _, err := os.Stat(secondOnly); !errors.Is(err, os.ErrNotExist) {
		t.Errorf("a backup the old key opens is still there: %v", err)
	}
	if rec := backupRecord(t, path); len(rec.Undecided) != 0 || len(rec.Unverified) != 0 {
		t.Errorf("record = %+v", rec)
	}
}

func TestRotationTestDiffersKeepsFiles(t *testing.T) {
	path, dir := withBackups(t)
	initVault(t)
	first := wrapsOf(t, path)
	waiting := []string{
		dayFile(dir, backupDay1),
		copyVault(t, path, dir, "tessera-backup-20260301.json"),
		copyVault(t, path, dir, "tessera-backup-20260302.json"),
	}
	putAnotherVault(t, path)
	stubClock(t, backupDay2)

	stdout, stderr := changePassphrase(t, "brand-new-pass")
	if strings.Contains(stdout, "Deleted") {
		t.Errorf("stdout = %q", stdout)
	}
	if want := undecidedWarning(3, dir, path); stderr != want {
		t.Errorf("stderr = %q, want %q", stderr, want)
	}
	assertFiles(t, dir, append(waiting, dayFile(dir, backupDay2))...)
	if rec := backupRecord(t, path); !slices.Equal(rec.Undecided, first) {
		t.Errorf("undecided = %v, want %v", rec.Undecided, first)
	}
}

func TestRotationTestUnreadableFolderMakesUndecided(t *testing.T) {
	path, dir := withBackups(t)
	initVault(t)
	waiting := []string{
		dayFile(dir, backupDay1),
		copyVault(t, path, dir, "tessera-backup-20260301.json"),
		copyVault(t, path, dir, "tessera-backup-20260302.json"),
	}
	putAnotherVault(t, path)
	stubClock(t, backupDay2)
	t.Setenv(backupDirEnv, "")
	changePassphrase(t, "brand-new-pass")
	t.Setenv(backupDirEnv, dir)

	if got, want := addAccount(t, "Alpha"), undecidedWarning(3, dir, path); got != want {
		t.Errorf("warnings = %q, want %q", got, want)
	}
	assertFiles(t, dir, append(waiting, dayFile(dir, backupDay2))...)
}

func TestFailedRotationWritesNoRecord(t *testing.T) {
	_, dir := withBackups(t)
	initVault(t)
	copyVault(t, filepath.Join(dir, store.BackupName(backupDay1)), dir, "tessera-backup-20260301.json")
	state := os.Getenv("XDG_STATE_HOME")
	records, backups := treeState(t, state), treeState(t, dir)
	t.Setenv("TESSERA_PASSPHRASE", "wrong-passphrase")
	t.Setenv("TESSERA_NEW_PASSPHRASE", "brand-new-pass")

	if _, _, err := runRootStreams(t, "vault", "passwd"); !errors.Is(err, vault.ErrWrongPassphrase) {
		t.Fatalf("err = %v", err)
	}
	if got := treeState(t, state); !maps.Equal(got, records) {
		t.Errorf("a failed rotation changed the state folder:\n got %v\nwant %v", got, records)
	}
	if got := treeState(t, dir); !maps.Equal(got, backups) {
		t.Errorf("a failed rotation changed the backup folder:\n got %v\nwant %v", got, backups)
	}
}

func TestKeyTestSkippedAfterOwnRotation(t *testing.T) {
	path, dir := withBackups(t)
	initVault(t)
	other := filepath.Join(dir, "tessera-backup-20260301.json")
	sealAt(t, other, "testpass123", nil)
	foreign := wrapsOf(t, other)
	if _, err := store.UpdateBackupRecord(path, true, func(r *store.BackupRecord) {
		r.Unverified = slices.Clone(foreign)
	}); err != nil {
		t.Fatal(err)
	}
	env, err := store.Load(path)
	if err != nil {
		t.Fatal(err)
	}
	accts, err := env.Open("testpass123")
	if err != nil {
		t.Fatal(err)
	}
	dek, _, err := env.Rotate("testpass123", accts)
	if err != nil {
		t.Fatal(err)
	}

	var warnings bytes.Buffer
	if _, err := saveVault(&warnings, func(string) {}, path, env, writeInfo{Kind: writeRotate, DEK: dek}); err != nil {
		t.Fatal(err)
	}
	if warnings.Len() != 0 {
		t.Errorf("warnings: %s", warnings.String())
	}
	rec := backupRecord(t, path)
	if !slices.Equal(rec.Unverified, foreign) || len(rec.Undecided) != 0 {
		t.Errorf("record = %+v, want the wrap still unverified and nothing undecided", rec)
	}
	assertFiles(t, dir, dayFile(dir, backupDay1), other)
}

func TestRotationWithBackupsOffCleanedWhenSet(t *testing.T) {
	path, dir := withBackups(t)
	initVault(t)
	copyVault(t, path, dir, "tessera-backup-20260301.json")
	copyVault(t, path, dir, "tessera-backup-20260302.json")
	t.Setenv(backupDirEnv, "")
	rekeyVault(t)
	t.Setenv(backupDirEnv, dir)
	stubClock(t, backupDay2)

	if got := addAccount(t, "Alpha"); got != "" {
		t.Errorf("warnings: %q", got)
	}
	assertFiles(t, dir, dayFile(dir, backupDay2))
	if backupRecord(t, path).CleanupOwed {
		t.Error("the cleanup is still owed after it deleted every old-key file")
	}
}

func TestRotationCountsCleanupDeletions(t *testing.T) {
	path, dir := withBackups(t)
	initVault(t)
	for day := 1; day <= 31; day++ {
		copyVault(t, path, dir, fmt.Sprintf("tessera-backup-202501%02d.json", day))
	}
	copyVault(t, path, dir, "tessera-backup-20250201.json")

	stdout, _ := rekeyVault(t)
	if want := "Deleted 32 older backups in " + dir + " that opened with the old key"; !strings.Contains(stdout, want) {
		t.Errorf("stdout lacks %q:\n%s", want, stdout)
	}
	assertFiles(t, dir, dayFile(dir, backupDay1))
}

func TestRotationKeepsCleanupOwedForAnUnreadableBackup(t *testing.T) {
	if runtime.GOOS == "windows" || os.Getuid() == 0 {
		t.Skip("needs a file the user cannot open")
	}
	path, dir := withBackups(t)
	initVault(t)
	stuck := copyVault(t, path, dir, "tessera-backup-20260301.json")
	copyVault(t, path, dir, "tessera-backup-20260302.json")
	if err := os.Chmod(stuck, 0); err != nil {
		t.Fatal(err)
	}
	t.Cleanup(func() { os.Chmod(stuck, 0o600) })

	stdout, stderr := changePassphrase(t, "brand-new-pass")
	if want := "Deleted 1 older backup in " + dir + " that opened with the old key"; !strings.Contains(stdout, want) {
		t.Errorf("stdout lacks %q:\n%s", want, stdout)
	}
	if want := "could not read 1 backup in " + dir + " to check whether it opens with a passphrase this vault no longer uses: " + stuck; !strings.Contains(stderr, want) {
		t.Errorf("stderr lacks %q:\n%s", want, stderr)
	}
	if !backupRecord(t, path).CleanupOwed {
		t.Fatal("an unread backup cleared the cleanup")
	}
	want := "Cleanup:  backups in " + dir + " that open with the old key are not all deleted yet; tess vault backup tries again"
	if lines := statusLines(t); !slices.Contains(lines, want) {
		t.Errorf("status lacks %q:\n%s", want, strings.Join(lines, "\n"))
	}
	if !statusCleanupOwed(t) {
		t.Error("status --json cleanup_owed = false")
	}

	if err := os.Chmod(stuck, 0o600); err != nil {
		t.Fatal(err)
	}
	if _, stderr, err := runRootStreams(t, "vault", "backup"); err != nil {
		t.Fatalf("vault backup: %v\n%s", err, stderr)
	}
	assertFiles(t, dir, dayFile(dir, backupDay1))
	if backupRecord(t, path).CleanupOwed {
		t.Error("the cleanup is still owed after the backup could be read")
	}
	if statusCleanupOwed(t) {
		t.Error("status --json cleanup_owed = true after the cleanup")
	}
}

func TestStatusShowsCleanupOwedWithBackupsOff(t *testing.T) {
	path, _ := withBackups(t)
	initVault(t)
	t.Setenv(backupDirEnv, "")
	if _, err := store.UpdateBackupRecord(path, true, func(r *store.BackupRecord) {
		r.Retired = []string{"0000"}
		r.CleanupOwed = true
	}); err != nil {
		t.Fatal(err)
	}
	want := "Cleanup:  backups that open with the old key are not all deleted yet; tess tries again once $" + backupDirEnv + " is set"
	if lines := statusLines(t); !slices.Contains(lines, want) {
		t.Errorf("status lacks %q:\n%s", want, strings.Join(lines, "\n"))
	}
}

func statusCleanupOwed(t *testing.T) bool {
	t.Helper()
	stdout, err := runRoot(t, "vault", "status", "--json")
	if err != nil {
		t.Fatalf("status --json: %v", err)
	}
	var st struct {
		CleanupOwed bool `json:"cleanup_owed"`
	}
	if err := json.Unmarshal([]byte(stdout), &st); err != nil {
		t.Fatalf("status --json: %v\n%s", err, stdout)
	}
	return st.CleanupOwed
}
