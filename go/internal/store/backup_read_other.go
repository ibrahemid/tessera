//go:build !unix && !windows

package store

import (
	"os"

	"github.com/ibrahemid/tessera/go/internal/vault"
)

func readBackupEnvelope(path string) (*vault.Envelope, os.FileInfo, error) {
	info, err := os.Lstat(path)
	if err != nil {
		return nil, nil, err
	}
	if !info.Mode().IsRegular() {
		return nil, info, &notRegularError{path: path}
	}
	f, err := os.Open(path)
	if err != nil {
		return nil, nil, err
	}
	defer f.Close()
	env, err := decodeBackup(f, path, info)
	return env, info, err
}
