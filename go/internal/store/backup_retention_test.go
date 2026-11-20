package store

import (
	"fmt"
	"os"
	"path/filepath"
	"slices"
	"testing"
	"time"

	"github.com/ibrahemid/tessera/go/internal/vault"
)

func lowerArgon2(t *testing.T) {
	t.Helper()
	old := vault.DefaultArgon2
	vault.DefaultArgon2 = vault.Argon2Params{V: old.V, M: 64, T: 1, P: 1}
	t.Cleanup(func() { vault.DefaultArgon2 = old })
}

func dayBefore(n int) string { return BackupName(passDay.AddDate(0, 0, -n)) }

func TestRetentionCountsOnlyRealDates(t *testing.T) {
	lowerArgon2(t)
	dir := t.TempDir()
	env := sealOne(t, "Now")
	var real []string
	for i := 1; i <= 10; i++ {
		real = append(real, plantBackup(t, dir, dayBefore(i), env))
	}
	for i := 0; i < BackupRetention-1; i++ {
		plantBackup(t, dir, fmt.Sprintf("tessera-backup-9999%04d.json", i), env)
	}
	if _, err := WriteBackup(BackupRequest{Dir: dir, Env: env, At: passDay}); err != nil {
		t.Fatal(err)
	}
	var gone []string
	for _, path := range real {
		if _, err := os.Stat(path); err != nil {
			gone = append(gone, filepath.Base(path))
		}
	}
	if len(gone) > 0 {
		t.Fatalf("%d dated backups deleted while %d names that are not dates were kept: %v", len(gone), BackupRetention-1, gone)
	}
}

func TestRetentionNeitherCountsNorPrunesUnrankedNames(t *testing.T) {
	lowerArgon2(t)
	dir := t.TempDir()
	env := sealOne(t, "Now")
	unranked := []string{
		"tessera-backup-20261121.json",
		"tessera-backup-20991231.json",
		"tessera-backup-20260230.json",
		"tessera-backup-20261300.json",
		"tessera-backup-00000000.json",
	}
	for _, name := range unranked {
		plantBackup(t, dir, name, env)
	}
	for i := 1; i <= BackupRetention+2; i++ {
		plantBackup(t, dir, dayBefore(i), env)
	}
	res, err := WriteBackup(BackupRequest{Dir: dir, Env: env, At: passDay})
	if err != nil {
		t.Fatal(err)
	}
	want := []string{
		filepath.Join(dir, dayBefore(BackupRetention+2)),
		filepath.Join(dir, dayBefore(BackupRetention+1)),
		filepath.Join(dir, dayBefore(BackupRetention)),
	}
	got := slices.Clone(res.Removed)
	slices.Sort(got)
	if !slices.Equal(got, want) {
		t.Fatalf("removed %v, want %v", got, want)
	}
	for _, name := range unranked {
		assertExists(t, filepath.Join(dir, name))
	}
}

func TestRetentionCandidatesArePastTheNewestDatedNames(t *testing.T) {
	keep := BackupName(passDay)
	names := []string{"tessera-backup-20991231.json", keep, "tessera-backup-20261300.json"}
	for i := 1; i <= BackupRetention+1; i++ {
		names = append(names, dayBefore(i))
	}
	got := retentionCandidates(names, keep, passDay.Truncate(24*time.Hour))
	if want := []string{dayBefore(BackupRetention), dayBefore(BackupRetention + 1)}; !slices.Equal(got, want) {
		t.Errorf("retentionCandidates = %v, want %v", got, want)
	}
	if got := retentionCandidates(names[:BackupRetention], keep, passDay); got != nil {
		t.Errorf("retentionCandidates with room left = %v", got)
	}
}

func TestRetentionDeletesOnlyOwnFiles(t *testing.T) {
	lowerArgon2(t)
	dir := t.TempDir()
	env := sealOne(t, "own")
	foreign := sealOne(t, "foreign")
	undecided := sealOne(t, "undecided")
	plantBackup(t, dir, dayBefore(1), foreign)
	plantBackup(t, dir, dayBefore(2), undecided)
	for i := 3; i <= BackupRetention+1; i++ {
		plantBackup(t, dir, dayBefore(i), env)
	}
	oldForeign := plantBackup(t, dir, dayBefore(BackupRetention+2), foreign)
	oldUndecided := plantBackup(t, dir, dayBefore(BackupRetention+3), undecided)

	res, err := WriteBackup(BackupRequest{Dir: dir, Env: env, At: passDay, Record: BackupRecord{Undecided: fingerprints(undecided)}})
	if err != nil {
		t.Fatal(err)
	}
	want := []string{filepath.Join(dir, dayBefore(BackupRetention)), filepath.Join(dir, dayBefore(BackupRetention+1))}
	if !slices.Equal(res.Removed, want) {
		t.Errorf("removed %v, want %v", res.Removed, want)
	}
	for _, path := range []string{filepath.Join(dir, dayBefore(1)), filepath.Join(dir, dayBefore(2)), oldForeign, oldUndecided} {
		assertExists(t, path)
	}
}

func TestRetentionDeletesSupersededFiles(t *testing.T) {
	lowerArgon2(t)
	dir := t.TempDir()
	cur := sealOne(t, "cur")
	old := sealOne(t, "old")
	for i := 1; i < BackupRetention; i++ {
		plantBackup(t, dir, dayBefore(i), cur)
	}
	a := plantBackup(t, dir, dayBefore(BackupRetention), old)
	b := plantBackup(t, dir, dayBefore(BackupRetention+1), old)

	res, err := WriteBackup(BackupRequest{Dir: dir, Env: cur, At: passDay, Record: BackupRecord{Superseded: fingerprints(old)}})
	if err != nil {
		t.Fatal(err)
	}
	if want := []string{a, b}; !slices.Equal(res.Removed, want) {
		t.Errorf("removed %v, want %v", res.Removed, want)
	}
	assertGone(t, a)
	assertGone(t, b)
}

func TestRetentionNamesRetiredRemovals(t *testing.T) {
	lowerArgon2(t)
	dir := t.TempDir()
	cur := sealOne(t, "cur")
	old := sealOne(t, "old")
	superseded := sealOne(t, "superseded")
	for i := 1; i < BackupRetention; i++ {
		plantBackup(t, dir, dayBefore(i), cur)
	}
	retired := plantBackup(t, dir, dayBefore(BackupRetention), old)
	current := plantBackup(t, dir, dayBefore(BackupRetention+1), cur)
	replaced := plantBackup(t, dir, dayBefore(BackupRetention+2), superseded)

	rec := BackupRecord{Retired: fingerprints(old), Superseded: fingerprints(superseded)}
	res, err := WriteBackup(BackupRequest{Dir: dir, Env: cur, At: passDay, Record: rec})
	if err != nil {
		t.Fatal(err)
	}
	if want := []string{retired, current, replaced}; !slices.Equal(res.Removed, want) {
		t.Errorf("removed %v, want %v", res.Removed, want)
	}
	if want := []string{retired}; !slices.Equal(res.RemovedRetired, want) {
		t.Errorf("retired removals %v, want %v", res.RemovedRetired, want)
	}
}

func TestOrdinaryWriteReadsOnlyDayFileAndCandidates(t *testing.T) {
	lowerArgon2(t)
	dir := t.TempDir()
	env := sealOne(t, "own")
	plantBackup(t, dir, BackupName(passDay), env)
	for i := 1; i <= BackupRetention+3; i++ {
		plantBackup(t, dir, dayBefore(i), env)
	}
	plantBackup(t, dir, "tessera-backup-20991231.json", env)

	var read []string
	readFn := readBackupFile
	readBackupFile = func(path string) (*vault.Envelope, os.FileInfo, error) {
		read = append(read, filepath.Base(path))
		return readFn(path)
	}
	t.Cleanup(func() { readBackupFile = readFn })

	res, err := WriteBackup(BackupRequest{Dir: dir, Env: env, At: passDay, Configured: true})
	if err != nil {
		t.Fatal(err)
	}
	want := []string{BackupName(passDay)}
	for i := BackupRetention; i <= BackupRetention+3; i++ {
		want = append(want, dayBefore(i))
	}
	if !slices.Equal(read, want) {
		t.Errorf("read %v, want only the day file and the retention candidates %v", read, want)
	}
	if len(res.Removed) != 4 {
		t.Errorf("removed %v", res.Removed)
	}
}

func TestBackupWriteSparesTheVaultItBacksUp(t *testing.T) {
	lowerArgon2(t)
	dir := t.TempDir()
	vaultPath := filepath.Join(dir, BackupName(passDay.AddDate(0, -3, 0)))
	env := sealOne(t, "Restored")
	if err := Save(vaultPath, env); err != nil {
		t.Fatal(err)
	}
	for i := 1; i <= BackupRetention; i++ {
		plantBackup(t, dir, dayBefore(i), env)
	}
	res, err := WriteBackup(BackupRequest{Dir: dir, VaultPath: vaultPath, Env: env, At: passDay})
	if err != nil {
		t.Fatal(err)
	}
	if _, err := os.Stat(vaultPath); err != nil {
		t.Fatalf("the backup write deleted the vault it backs up (%s): %v", filepath.Base(vaultPath), err)
	}
	if slices.Contains(res.Removed, vaultPath) {
		t.Errorf("removed lists the vault: %v", res.Removed)
	}
}

func TestBackupWriteSparesTheVaultThroughAnotherName(t *testing.T) {
	lowerArgon2(t)
	dir := t.TempDir()
	vaultPath := filepath.Join(t.TempDir(), "vault.json")
	env := sealOne(t, "Linked")
	if err := Save(vaultPath, env); err != nil {
		t.Fatal(err)
	}
	for i := 1; i < BackupRetention; i++ {
		plantBackup(t, dir, dayBefore(i), env)
	}
	alias := filepath.Join(dir, dayBefore(BackupRetention+1))
	if err := os.Link(vaultPath, alias); err != nil {
		t.Skipf("hard links unavailable: %v", err)
	}
	if _, err := WriteBackup(BackupRequest{Dir: dir, VaultPath: vaultPath, Env: env, At: passDay}); err != nil {
		t.Fatal(err)
	}
	if _, err := os.Stat(alias); err != nil {
		t.Fatalf("retention deleted a name of the vault file: %v", err)
	}
}
