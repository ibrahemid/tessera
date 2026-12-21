package store

import (
	"bytes"
	"encoding/json"
	"os"
	"os/exec"
	"path/filepath"
	"reflect"
	"regexp"
	"runtime"
	"slices"
	"testing"
	"time"

	"github.com/ibrahemid/tessera/go/internal/procenv"
)

const stateChildEnv = "TESSERA_STORE_STATE_CHILD"

var stateNamePattern = regexp.MustCompile(`^[0-9a-f]{64}\.json$`)

func useStateDir(t *testing.T) string {
	t.Helper()
	dir := t.TempDir()
	t.Setenv("XDG_STATE_HOME", dir)
	return dir
}

func TestBackupStatePathIsPerVault(t *testing.T) {
	state := useStateDir(t)
	vaults := t.TempDir()
	a := filepath.Join(vaults, "a", "vault.json")
	b := filepath.Join(vaults, "b", "vault.json")
	pa, err := BackupStatePath(a)
	if err != nil {
		t.Fatal(err)
	}
	pb, err := BackupStatePath(b)
	if err != nil {
		t.Fatal(err)
	}
	if pa == pb {
		t.Fatalf("two vaults share the record %s", pa)
	}
	for _, p := range []string{pa, pb} {
		if filepath.Dir(p) != filepath.Join(state, "tessera", "backups") || !stateNamePattern.MatchString(filepath.Base(p)) {
			t.Errorf("record path %s, want <state>/tessera/backups/<sha256>.json", p)
		}
	}
	same, err := BackupStatePath(filepath.Join(vaults, "a", ".", "x", "..", "vault.json"))
	if err != nil {
		t.Fatal(err)
	}
	if same != pa {
		t.Errorf("an unclean spelling of the same path gave %s, want %s", same, pa)
	}

	if _, err := UpdateBackupRecord(a, true, func(r *BackupRecord) { r.Retire([]string{"x"}, nil) }); err != nil {
		t.Fatal(err)
	}
	if got, ok := LoadBackupRecord(b); ok || got.CleanupOwed {
		t.Errorf("the other vault read %+v, %v; want no record", got, ok)
	}
}

func TestDamagedStateRetiresNothing(t *testing.T) {
	useStateDir(t)
	vaultPath := filepath.Join(t.TempDir(), "vault.json")
	statePath, err := BackupStatePath(vaultPath)
	if err != nil {
		t.Fatal(err)
	}
	abs, err := filepath.Abs(vaultPath)
	if err != nil {
		t.Fatal(err)
	}
	stored := func(version int, vault string) []byte {
		data, err := json.Marshal(map[string]any{
			"version": version, "vault": vault,
			"retired": []string{"x"}, "cleanup_owed": true, "superseded": []string{"s"},
		})
		if err != nil {
			t.Fatal(err)
		}
		return data
	}
	cases := map[string][]byte{
		"garbage":       []byte(`{"version":1,"retired":["x"`),
		"wrong version": stored(2, abs),
		"other vault":   stored(1, abs+".other"),
	}
	for name, data := range cases {
		t.Run(name, func(t *testing.T) {
			if err := os.MkdirAll(filepath.Dir(statePath), 0o700); err != nil {
				t.Fatal(err)
			}
			if err := os.WriteFile(statePath, data, 0o600); err != nil {
				t.Fatal(err)
			}
			r, ok := LoadBackupRecord(vaultPath)
			if !ok {
				t.Error("a damaged record file must still count as present")
			}
			if r.CleanupOwed || len(r.Retired) != 0 || len(r.Superseded) != 0 {
				t.Errorf("damaged record read as %+v, want empty", r)
			}
			if r.IsCleanupTarget([]string{"x"}, []string{"b"}) || r.Belongs([]string{"s"}, []string{"b"}) {
				t.Error("a damaged record must neither retire nor claim a file")
			}
			got, err := UpdateBackupRecord(vaultPath, false, func(r *BackupRecord) {})
			if err != nil {
				t.Fatal(err)
			}
			if got.CleanupOwed || len(got.Retired) != 0 {
				t.Errorf("update over a damaged record gave %+v, want empty", got)
			}
		})
	}

	if err := os.WriteFile(statePath, stored(1, abs), 0o600); err != nil {
		t.Fatal(err)
	}
	if r, ok := LoadBackupRecord(vaultPath); !ok || !r.CleanupOwed || !slices.Equal(r.Retired, []string{"x"}) {
		t.Errorf("a valid record read as %+v, %v", r, ok)
	}
}

func TestStateSurvivesNewProcess(t *testing.T) {
	if vaultPath := os.Getenv(stateChildEnv); vaultPath != "" {
		if _, err := UpdateBackupRecord(vaultPath, true, func(r *BackupRecord) {
			r.Backed([]string{"a"}, "digest")
			r.Retire([]string{"x"}, []string{"a"})
			r.Undecided = []string{"u"}
			r.Counted(2)
			r.MarkReported()
		}); err != nil {
			t.Fatal(err)
		}
		return
	}
	useStateDir(t)
	vaultPath := filepath.Join(t.TempDir(), "vault.json")
	cmd := exec.Command(os.Args[0], "-test.run=^TestStateSurvivesNewProcess$")
	cmd.Env = append(procenv.Child(), stateChildEnv+"="+vaultPath)
	if out, err := cmd.CombinedOutput(); err != nil {
		t.Fatalf("child: %v\n%s", err, out)
	}
	r, ok := LoadBackupRecord(vaultPath)
	if !ok {
		t.Fatal("the record written by another process is missing")
	}
	want := BackupRecord{
		BackedUp: []string{"a"}, Superseded: []string{}, Retired: []string{"x"}, Unverified: []string{},
		Undecided: []string{"u"}, CleanupOwed: true, UndecidedFiles: 2, UndecidedReported: true, VaultSHA256: "digest",
	}
	if !reflect.DeepEqual(r, want) {
		t.Errorf("record = %+v, want %+v", r, want)
	}
}

func TestUpdateWithoutFolderCreatesNoFile(t *testing.T) {
	state := useStateDir(t)
	vaultPath := filepath.Join(t.TempDir(), "vault.json")
	r, err := UpdateBackupRecord(vaultPath, false, func(r *BackupRecord) { r.Retire([]string{"x"}, nil) })
	if err != nil {
		t.Fatal(err)
	}
	if !r.CleanupOwed {
		t.Error("the update must still run on the empty record")
	}
	if entries, err := os.ReadDir(state); err != nil || len(entries) != 0 {
		t.Fatalf("state folder holds %v (%v), want nothing", entries, err)
	}

	if _, err := UpdateBackupRecord(vaultPath, true, func(r *BackupRecord) {}); err != nil {
		t.Fatal(err)
	}
	r, err = UpdateBackupRecord(vaultPath, false, func(r *BackupRecord) { r.Retire([]string{"y"}, nil) })
	if err != nil {
		t.Fatal(err)
	}
	if got, ok := LoadBackupRecord(vaultPath); !ok || !got.CleanupOwed || !slices.Equal(got.Retired, []string{"y"}) {
		t.Errorf("an existing record must still be updated: %+v, %v", got, ok)
	}
}

func TestLoadNeverWrites(t *testing.T) {
	state := useStateDir(t)
	vaultPath := filepath.Join(t.TempDir(), "vault.json")
	if _, ok := LoadBackupRecord(vaultPath); ok {
		t.Fatal("no record was written yet")
	}
	if entries, err := os.ReadDir(state); err != nil || len(entries) != 0 {
		t.Fatalf("loading created %v (%v)", entries, err)
	}
	if _, err := UpdateBackupRecord(vaultPath, true, func(r *BackupRecord) { r.Supersede([]string{"s"}, nil) }); err != nil {
		t.Fatal(err)
	}
	statePath, err := BackupStatePath(vaultPath)
	if err != nil {
		t.Fatal(err)
	}
	old := time.Now().Add(-time.Hour).Truncate(time.Second)
	if err := os.Chtimes(statePath, old, old); err != nil {
		t.Fatal(err)
	}
	before, err := os.ReadFile(statePath)
	if err != nil {
		t.Fatal(err)
	}
	beforeEntries, err := os.ReadDir(filepath.Dir(statePath))
	if err != nil {
		t.Fatal(err)
	}
	if _, ok := LoadBackupRecord(vaultPath); !ok {
		t.Fatal("record missing")
	}
	after, err := os.ReadFile(statePath)
	if err != nil {
		t.Fatal(err)
	}
	info, err := os.Stat(statePath)
	if err != nil {
		t.Fatal(err)
	}
	afterEntries, err := os.ReadDir(filepath.Dir(statePath))
	if err != nil {
		t.Fatal(err)
	}
	if !bytes.Equal(before, after) || !info.ModTime().Equal(old) || len(afterEntries) != len(beforeEntries) {
		t.Error("loading the record changed the state folder")
	}
}

func TestStateFileIsPrivate(t *testing.T) {
	if runtime.GOOS == "windows" {
		t.Skip("POSIX modes")
	}
	useStateDir(t)
	vaultPath := filepath.Join(t.TempDir(), "vault.json")
	if _, err := UpdateBackupRecord(vaultPath, true, func(r *BackupRecord) {}); err != nil {
		t.Fatal(err)
	}
	statePath, err := BackupStatePath(vaultPath)
	if err != nil {
		t.Fatal(err)
	}
	for path, want := range map[string]os.FileMode{statePath: 0o600, filepath.Dir(statePath): 0o700, filepath.Dir(filepath.Dir(statePath)): 0o700} {
		info, err := os.Stat(path)
		if err != nil {
			t.Fatal(err)
		}
		if got := info.Mode().Perm(); got != want {
			t.Errorf("%s mode %o, want %o", path, got, want)
		}
	}
}
