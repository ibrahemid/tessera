//go:build !windows

package store

import (
	"os"
)

func mkdirPrivate(dir string) error { return os.MkdirAll(dir, 0o700) }

func readFile(path string) ([]byte, error) { return readCappedFile(path) }

var removeFile = os.Remove

func renameReplace(from, to string) error { return os.Rename(from, to) }

func createTemp(dir, prefix string) (*os.File, error) {
	f, err := os.CreateTemp(dir, prefix+"*.tmp")
	if err != nil {
		return nil, err
	}
	if err := f.Chmod(0o600); err != nil {
		f.Close()
		os.Remove(f.Name())
		return nil, err
	}
	return f, nil
}
