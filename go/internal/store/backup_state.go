package store

import (
	"crypto/sha256"
	"encoding/hex"
	"encoding/json"
	"errors"
	"fmt"
	"io/fs"
	"os"
	"path/filepath"
)

const backupStateVersion = 1

// BackupStateError reports a backup record that could not be read for an
// update or written.
type BackupStateError struct {
	Path string
	Err  error
}

func (e *BackupStateError) Error() string {
	return fmt.Sprintf("store: backup record %s: %v", e.Path, e.Err)
}

func (e *BackupStateError) Unwrap() error { return e.Err }

type backupStateFile struct {
	Version int    `json:"version"`
	Vault   string `json:"vault"`
	BackupRecord
}

// BackupStatePath returns the file holding the backup record of the vault at
// vaultPath: <state dir>/backups/<hex SHA-256 of the absolute path>.json.
func BackupStatePath(vaultPath string) (string, error) {
	abs, err := filepath.Abs(vaultPath)
	if err != nil {
		return "", fmt.Errorf("store: resolve %s: %w", vaultPath, err)
	}
	dir, err := stateDir()
	if err != nil {
		return "", err
	}
	sum := sha256.Sum256([]byte(abs))
	return filepath.Join(dir, "backups", hex.EncodeToString(sum[:])+".json"), nil
}

// LoadBackupRecord reads the backup record of the vault at vaultPath without
// writing anything. It reports false when no record file exists. A damaged
// file, one of another format version or one naming another vault reads as an
// empty record.
func LoadBackupRecord(vaultPath string) (BackupRecord, bool) {
	statePath, err := BackupStatePath(vaultPath)
	if err != nil {
		return BackupRecord{}, false
	}
	abs, _ := filepath.Abs(vaultPath)
	return readBackupState(statePath, abs)
}

// UpdateBackupRecord applies fn to the backup record of the vault at
// vaultPath under the record's lock and writes the result owner-only. When no
// record exists and create is false, fn runs on an empty record and nothing is
// written. Callers holding the vault lock take it before this one.
func UpdateBackupRecord(vaultPath string, create bool, fn func(*BackupRecord)) (BackupRecord, error) {
	statePath, err := BackupStatePath(vaultPath)
	if err != nil {
		return BackupRecord{}, err
	}
	abs, err := filepath.Abs(vaultPath)
	if err != nil {
		return BackupRecord{}, err
	}
	if !create {
		if _, err := os.Lstat(statePath); errors.Is(err, fs.ErrNotExist) {
			var r BackupRecord
			fn(&r)
			return r, nil
		}
	}
	if err := mkdirPrivate(filepath.Dir(statePath)); err != nil {
		return BackupRecord{}, &BackupStateError{Path: statePath, Err: err}
	}
	lock, err := Acquire(statePath)
	if err != nil {
		return BackupRecord{}, &BackupStateError{Path: statePath, Err: err}
	}
	defer lock.Release()
	r, exists := readBackupState(statePath, abs)
	fn(&r)
	if !exists && !create {
		return r, nil
	}
	data, err := json.Marshal(backupStateFile{Version: backupStateVersion, Vault: abs, BackupRecord: r.withEmptyLists()})
	if err != nil {
		return r, &BackupStateError{Path: statePath, Err: err}
	}
	if err := writeAtomic(statePath, data, true, vaultTempPrefix); err != nil {
		return r, &BackupStateError{Path: statePath, Err: err}
	}
	return r, nil
}

func readBackupState(statePath, vaultPath string) (BackupRecord, bool) {
	data, err := readFile(statePath)
	if errors.Is(err, fs.ErrNotExist) {
		return BackupRecord{}, false
	}
	if err != nil {
		return BackupRecord{}, true
	}
	var file backupStateFile
	if err := json.Unmarshal(data, &file); err != nil || file.Version != backupStateVersion || file.Vault != vaultPath {
		return BackupRecord{}, true
	}
	return file.BackupRecord, true
}

func (r BackupRecord) withEmptyLists() BackupRecord {
	for _, list := range []*[]string{&r.BackedUp, &r.Superseded, &r.Retired, &r.Unverified, &r.Undecided} {
		if *list == nil {
			*list = []string{}
		}
	}
	return r
}
