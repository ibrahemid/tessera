package store

import (
	"bytes"
	"os"
	"path/filepath"
	"testing"

	"github.com/ibrahemid/tessera/go/internal/vault"
)

func envBytes(t *testing.T, env *vault.Envelope) []byte {
	t.Helper()
	data, err := env.Marshal()
	if err != nil {
		t.Fatal(err)
	}
	return data
}

func TestKeyTestFilePicksNewestCarryingFile(t *testing.T) {
	lowerArgon2(t)
	dir := t.TempDir()
	older := sealOne(t, "older")
	newer := withIssuer(t, older, "newer")
	plantBackup(t, dir, dayBefore(1), sealOne(t, "foreign"))
	plantBackup(t, dir, dayBefore(2), newer)
	plantBackup(t, dir, dayBefore(5), older)
	plantBackup(t, dir, "tessera-backup-29991231.json.bak", withIssuer(t, older, "decoy"))

	got, err := KeyTestFile(dir, "", fingerprints(older))
	if err != nil {
		t.Fatal(err)
	}
	if got == nil || !bytes.Equal(envBytes(t, got), envBytes(t, newer)) {
		t.Fatalf("KeyTestFile returned %v, want the backup at %s", got, dayBefore(2))
	}
}

func TestKeyTestFileSkipsVaultAndUnreadable(t *testing.T) {
	lowerArgon2(t)
	dir := t.TempDir()
	env := sealOne(t, "v")
	vaultPath := filepath.Join(dir, dayBefore(1))
	if err := Save(vaultPath, withIssuer(t, env, "vault")); err != nil {
		t.Fatal(err)
	}
	if err := os.WriteFile(filepath.Join(dir, dayBefore(2)), []byte("not a vault"), 0o600); err != nil {
		t.Fatal(err)
	}
	outside := plantBackup(t, t.TempDir(), "outside.json", withIssuer(t, env, "link"))
	_ = os.Symlink(outside, filepath.Join(dir, dayBefore(3)))
	want := withIssuer(t, env, "file")
	plantBackup(t, dir, dayBefore(4), want)

	got, err := KeyTestFile(dir, vaultPath, fingerprints(env))
	if err != nil {
		t.Fatal(err)
	}
	if got == nil || !bytes.Equal(envBytes(t, got), envBytes(t, want)) {
		t.Fatalf("KeyTestFile returned %v, want the backup at %s", got, dayBefore(4))
	}
}

func TestKeyTestFileNone(t *testing.T) {
	lowerArgon2(t)
	dir := t.TempDir()
	env := sealOne(t, "own")
	plantBackup(t, dir, dayBefore(1), sealOne(t, "foreign"))

	if got, err := KeyTestFile(dir, "", fingerprints(env)); got != nil || err != nil {
		t.Errorf("KeyTestFile with no carrying file = %v, %v", got, err)
	}
	missing := filepath.Join(dir, "missing")
	if got, err := KeyTestFile(missing, "", nil); got != nil || err != nil {
		t.Errorf("KeyTestFile with no wraps = %v, %v; want no listing", got, err)
	}
	if got, err := KeyTestFile(missing, "", fingerprints(env)); got != nil || err == nil {
		t.Errorf("KeyTestFile on a missing folder = %v, %v; want the listing error", got, err)
	}
}
