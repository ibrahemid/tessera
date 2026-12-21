package store

import (
	"bytes"
	"errors"
	"os"
	"path/filepath"
	"slices"
	"testing"
	"time"

	"github.com/ibrahemid/tessera/go/internal/account"
	"github.com/ibrahemid/tessera/go/internal/vault"
)

func encodedSize(t *testing.T, env *vault.Envelope) int64 {
	t.Helper()
	data, err := env.Marshal()
	if err != nil {
		t.Fatal(err)
	}
	return int64(len(data))
}

func sealIssuers(t *testing.T, issuers ...string) *vault.Envelope {
	t.Helper()
	accts := make([]account.Account, len(issuers))
	for i, issuer := range issuers {
		accts[i] = account.Account{ID: issuer, Type: account.TOTP, Issuer: issuer, Account: "a",
			Secret: []byte("12345678901234567890"), Algorithm: "SHA1", Digits: 6, Period: 30}
	}
	env, err := vault.Seal(accts, "pw")
	if err != nil {
		t.Fatal(err)
	}
	return env
}

func plantStaleTemp(t *testing.T, path string) {
	t.Helper()
	if err := os.WriteFile(path, []byte("left by a crash"), 0o600); err != nil {
		t.Fatal(err)
	}
	old := time.Now().Add(-72 * time.Hour)
	if err := os.Chtimes(path, old, old); err != nil {
		t.Fatal(err)
	}
}

func assertTooLarge(t *testing.T, err error, path string, size, limit int64) {
	t.Helper()
	var tooLarge *WriteTooLargeError
	if !errors.As(err, &tooLarge) {
		t.Fatalf("err = %v, want a *WriteTooLargeError", err)
	}
	if tooLarge.Path != path || tooLarge.Size != size || tooLarge.Limit != limit {
		t.Errorf("error = %+v, want path %s, size %d, limit %d", tooLarge, path, size, limit)
	}
}

func TestSaveAtTheLimitWritesAndReadsBack(t *testing.T) {
	lowerArgon2(t)
	path := filepath.Join(t.TempDir(), "vault.json")
	env := sealOne(t, "fits")
	want, err := env.Marshal()
	if err != nil {
		t.Fatal(err)
	}
	defer LimitSizeForTest(int64(len(want)))()

	if err := Save(path, env); err != nil {
		t.Fatalf("Save at the limit: %v", err)
	}
	if got := readBytes(t, path); !bytes.Equal(got, want) {
		t.Fatal("the vault on disk differs from the encoded envelope")
	}
	if _, err := Load(path); err != nil {
		t.Fatalf("Load after Save at the limit: %v", err)
	}
}

func TestSaveOverTheLimitChangesNothing(t *testing.T) {
	lowerArgon2(t)
	dir := t.TempDir()
	path := filepath.Join(dir, "vault.json")
	if err := Save(path, sealOne(t, "first")); err != nil {
		t.Fatal(err)
	}
	if err := Save(path, sealOne(t, "second")); err != nil {
		t.Fatal(err)
	}
	stale := filepath.Join(dir, ".tess-1.tmp")
	plantStaleTemp(t, stale)
	vaultBefore, bakBefore, namesBefore := readBytes(t, path), readBytes(t, BackupPath(path)), dirNames(t, dir)
	big := sealIssuers(t, "one", "two", "three")
	size := encodedSize(t, big)
	defer LimitSizeForTest(size - 1)()

	assertTooLarge(t, Save(path, big), path, size, size-1)
	if !bytes.Equal(readBytes(t, path), vaultBefore) {
		t.Error("the vault changed")
	}
	if !bytes.Equal(readBytes(t, BackupPath(path)), bakBefore) {
		t.Error("the backup changed")
	}
	if got := dirNames(t, dir); !slices.Equal(got, namesBefore) {
		t.Errorf("folder = %v, want %v", got, namesBefore)
	}

	fresh := filepath.Join(dir, "new", "vault.json")
	assertTooLarge(t, Save(fresh, big), fresh, size, size-1)
	if _, err := os.Lstat(filepath.Dir(fresh)); err == nil {
		t.Error("a refused Save created the vault folder")
	}
}

func TestCheckSizeMatchesSave(t *testing.T) {
	lowerArgon2(t)
	path := filepath.Join(t.TempDir(), "vault.json")
	env := sealOne(t, "x")
	size := encodedSize(t, env)

	restore := LimitSizeForTest(size)
	if err := CheckSize(path, env); err != nil {
		t.Errorf("CheckSize at the limit: %v", err)
	}
	restore()
	defer LimitSizeForTest(size - 1)()
	assertTooLarge(t, CheckSize(path, env), path, size, size-1)
	if _, err := os.Lstat(path); err == nil {
		t.Error("CheckSize wrote a file")
	}
}

func TestWriteVaultCopyRefusesACopyOverTheLimit(t *testing.T) {
	lowerArgon2(t)
	dir := t.TempDir()
	dst := filepath.Join(dir, "copy.json")
	env := sealOne(t, "x")
	size := encodedSize(t, env)

	restore := LimitSizeForTest(size - 1)
	assertTooLarge(t, WriteVaultCopy(dst, env, false), dst, size, size-1)
	if names := dirNames(t, dir); len(names) != 0 {
		t.Fatalf("a refused copy left %v", names)
	}
	restore()

	defer LimitSizeForTest(size)()
	if err := WriteVaultCopy(dst, env, false); err != nil {
		t.Fatalf("WriteVaultCopy at the limit: %v", err)
	}
	if _, err := Load(dst); err != nil {
		t.Fatalf("Load the copy: %v", err)
	}
}

func TestWriteBackupOverTheLimitWritesNoDayFile(t *testing.T) {
	lowerArgon2(t)
	dir := t.TempDir()
	vaultPath := filepath.Join(t.TempDir(), "vault.json")
	env := sealOne(t, "a")
	if err := Save(vaultPath, env); err != nil {
		t.Fatal(err)
	}
	at := time.Date(2026, 3, 5, 12, 0, 0, 0, time.UTC)
	if _, err := WriteBackup(BackupRequest{Dir: dir, VaultPath: vaultPath, Env: env, At: at, Configured: true}); err != nil {
		t.Fatal(err)
	}
	day := filepath.Join(dir, BackupName(at))
	plantStaleTemp(t, filepath.Join(dir, ".tessera-backup-x1.tmp"))
	dayBefore, namesBefore := readBytes(t, day), dirNames(t, dir)
	big := sealIssuers(t, "one", "two", "three")
	size := encodedSize(t, big)
	defer LimitSizeForTest(size - 1)()

	res, err := WriteBackup(BackupRequest{Dir: dir, VaultPath: vaultPath, Env: big, At: at, Configured: true})
	var writeErr *BackupWriteError
	if !errors.As(err, &writeErr) || writeErr.Path != day {
		t.Fatalf("WriteBackup = %v, want a *BackupWriteError for %s", err, day)
	}
	assertTooLarge(t, err, day, size, size-1)
	if res == nil || res.Written != nil || res.Path != "" {
		t.Errorf("result = %+v, want nothing written", res)
	}
	if !bytes.Equal(readBytes(t, day), dayBefore) {
		t.Error("the day file changed")
	}
	if got := dirNames(t, dir); !slices.Equal(got, namesBefore) {
		t.Errorf("folder = %v, want %v", got, namesBefore)
	}
}

// envelopeOfSize returns an envelope that encodes to exactly size bytes. Its
// payload is not a sealed account list.
func envelopeOfSize(t *testing.T, size int64) *vault.Envelope {
	t.Helper()
	env := sealOne(t, "x")
	params := *env.Wraps[0].Params
	params.T = 1
	env.Wraps[0].Params = &params
	env.Payload.CT = make([]byte, 3)
	gap := size - encodedSize(t, env)
	env.Payload.CT = make([]byte, 3+gap/4*3)
	params.T = []uint32{1, 10, 100, 1000}[gap%4]
	if got := encodedSize(t, env); got != size {
		t.Fatalf("envelope encodes to %d bytes, want %d", got, size)
	}
	return env
}

func TestReaderAndWriterShareTheLimit(t *testing.T) {
	lowerArgon2(t)
	dir := t.TempDir()
	path := filepath.Join(dir, "vault.json")

	if err := Save(path, envelopeOfSize(t, MaxVaultSize)); err != nil {
		t.Fatalf("Save at %d bytes: %v", MaxVaultSize, err)
	}
	if _, err := Load(path); err != nil {
		t.Fatalf("Load at %d bytes: %v", MaxVaultSize, err)
	}

	over := envelopeOfSize(t, MaxVaultSize+1)
	before := readBytes(t, path)
	assertTooLarge(t, Save(path, over), path, MaxVaultSize+1, MaxVaultSize)
	if !bytes.Equal(readBytes(t, path), before) {
		t.Error("a refused Save changed the vault")
	}
	data, err := over.Marshal()
	if err != nil {
		t.Fatal(err)
	}
	raw := filepath.Join(dir, "over.json")
	if err := os.WriteFile(raw, data, 0o600); err != nil {
		t.Fatal(err)
	}
	var tooLarge *TooLargeError
	if _, err := Load(raw); !errors.As(err, &tooLarge) || tooLarge.Limit != MaxVaultSize {
		t.Fatalf("Load at %d bytes = %v, want a *TooLargeError at %d", MaxVaultSize+1, err, MaxVaultSize)
	}
}
