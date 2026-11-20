//go:build windows

package store

import (
	"os"

	"github.com/ibrahemid/tessera/go/internal/vault"
)

func readBackupEnvelope(path string) (*vault.Envelope, os.FileInfo, error) {
	before, err := os.Lstat(path)
	if err != nil {
		return nil, nil, err
	}
	if !before.Mode().IsRegular() {
		return nil, before, &notRegularError{path: path}
	}
	f, err := os.Open(path)
	if err != nil {
		return nil, nil, err
	}
	defer f.Close()
	info, err := f.Stat()
	if err != nil {
		return nil, nil, err
	}
	if !os.SameFile(before, info) {
		return nil, info, &notRegularError{path: path}
	}
	env, err := decodeBackup(f, path, info)
	return env, info, err
}
