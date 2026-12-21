//go:build unix

package store

import (
	"os"
	"syscall"

	"github.com/ibrahemid/tessera/go/internal/vault"
)

func readBackupEnvelope(path string) (*vault.Envelope, os.FileInfo, error) {
	f, err := os.OpenFile(path, os.O_RDONLY|syscall.O_NOFOLLOW|syscall.O_NONBLOCK, 0)
	if err != nil {
		if info, lerr := os.Lstat(path); lerr == nil && !info.Mode().IsRegular() {
			return nil, info, &notRegularError{path: path}
		}
		return nil, nil, err
	}
	defer f.Close()
	info, err := f.Stat()
	if err != nil {
		return nil, nil, err
	}
	if !info.Mode().IsRegular() {
		return nil, info, &notRegularError{path: path}
	}
	env, err := decodeBackup(f, path, info)
	return env, info, err
}
