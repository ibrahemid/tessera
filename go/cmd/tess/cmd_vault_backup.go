package main

import (
	"errors"
	"fmt"
	"os"
	"path/filepath"

	"github.com/ibrahemid/tessera/go/internal/store"
	"github.com/ibrahemid/tessera/go/internal/ui"
	"github.com/spf13/cobra"
)

var (
	errNoBackupDir         = errors.New("no backup folder; set $TESSERA_BACKUP_DIR to a folder or pass --to")
	errDecisionOtherFolder = errors.New("--delete-old-key and --keep-old-key apply to $TESSERA_BACKUP_DIR; drop --to")
)

// backupFailedError reports the failure that stopped a tess vault backup run.
type backupFailedError struct {
	dir string
	err error
}

func (e *backupFailedError) Error() string { return backupWarning(e.dir, e.err) }

func (e *backupFailedError) Unwrap() error { return e.err }

// nothingUndecidedError reports a decision flag given while no backup in dir
// waits for one.
type nothingUndecidedError struct {
	dir string
}

func (e *nothingUndecidedError) Error() string {
	return fmt.Sprintf("no backups in %s are waiting for --delete-old-key or --keep-old-key", e.dir)
}

func newVaultBackupCmd() *cobra.Command {
	var to string
	var deleteOld, keepOld bool
	cmd := &cobra.Command{
		Use:   "backup",
		Short: "Write today's backup file now",
		Long: `Write the vault to tessera-backup-YYYYMMDD.json, named by the UTC date, in
$TESSERA_BACKUP_DIR or the folder given with --to. A file of that name is
replaced only when it is a backup of this vault; any other file there stops the
write. The file keeps only the passphrase unlock and opens with the vault
passphrase. The folder keeps the 30 newest backup files; older backups of this
vault are deleted, and no other file in it is changed.

Backups that open with a key this vault does not use are kept until you choose:
--delete-old-key deletes them, --keep-old-key keeps them.

With $TESSERA_BACKUP_DIR set, every change to the vault writes this file too.`,
		Args: cobra.NoArgs,
		RunE: func(cmd *cobra.Command, args []string) error {
			deciding := deleteOld || keepOld
			if deciding && to != "" {
				if err := checkDecisionFolder(to); err != nil {
					return err
				}
			}
			dir, err := backupFolder(to)
			if err != nil {
				return err
			}
			env := os.Getenv(backupDirEnv)
			configured := env != "" && filepath.Clean(dir) == filepath.Clean(env)
			if deciding {
				path, err := store.Resolve(vaultPath)
				if err != nil {
					return err
				}
				if rec, _ := store.LoadBackupRecord(path); len(rec.Undecided) == 0 {
					return &nothingUndecidedError{dir: dir}
				}
			}
			s, err := openSession()
			if err != nil {
				return err
			}
			defer s.close()
			kept := 0
			var stateErr error
			if configured {
				current := s.env.PassphraseWrapFingerprints()
				_, stateErr = store.UpdateBackupRecord(s.path, true, func(r *store.BackupRecord) {
					switch {
					case keepOld:
						kept = r.UndecidedFiles
						r.KeepUndecided()
					case deleteOld:
						r.DeleteUndecided()
					}
					r.Observe(current)
				})
				if deciding && stateErr != nil {
					return &backupFailedError{dir: dir, err: stateErr}
				}
			}
			res, rec, err := runBackupPass(s.path, s.env, s.dek, dir, configured, true)
			if res == nil {
				return errors.Join(stateErr, err)
			}
			var dayErr error
			var others []error
			for _, e := range backupFailures(errors.Join(stateErr, err)) {
				if dayErr == nil && isDayWriteFailure(e) {
					dayErr = e
					continue
				}
				others = append(others, e)
			}
			w := cmd.ErrOrStderr()
			if res.Path != "" {
				out(cmd, "Wrote %s", ui.Sanitize(res.Path))
			}
			if n := len(res.Removed) + len(res.Cleaned); n > 0 {
				out(cmd, "Deleted %s", backupCount(n))
			}
			switch {
			case kept == 1:
				out(cmd, "Kept 1 backup in %s", ui.Sanitize(dir))
			case kept > 1:
				out(cmd, "Kept %d backups in %s", kept, ui.Sanitize(dir))
			}
			warnBackup(w, dir, errors.Join(others...))
			if configured && !deciding && rec.UndecidedFiles > 0 {
				warnUndecided(w, dir, s.path, rec.UndecidedFiles)
				if rec.NeedsReport() {
					markUndecidedReported(w, dir, s.path, errors.Join(others...))
				}
			}
			if dayErr != nil {
				return &backupFailedError{dir: dir, err: dayErr}
			}
			return nil
		},
	}
	cmd.Flags().StringVar(&to, "to", "", "write to this folder instead of $TESSERA_BACKUP_DIR")
	cmd.Flags().BoolVar(&deleteOld, "delete-old-key", false, "delete the backups in $TESSERA_BACKUP_DIR that open with a key this vault does not use")
	cmd.Flags().BoolVar(&keepOld, "keep-old-key", false, "keep those backups and stop warning about them")
	cmd.MarkFlagsMutuallyExclusive("delete-old-key", "keep-old-key")
	return cmd
}

// checkDecisionFolder fails unless to names the folder in $TESSERA_BACKUP_DIR.
func checkDecisionFolder(to string) error {
	env := os.Getenv(backupDirEnv)
	if env == "" {
		return errDecisionOtherFolder
	}
	abs, err := filepath.Abs(to)
	if err != nil || filepath.Clean(abs) != filepath.Clean(env) {
		return errDecisionOtherFolder
	}
	return nil
}

func backupFolder(to string) (string, error) {
	if to != "" {
		dir, err := filepath.Abs(to)
		if err != nil {
			return "", err
		}
		return dir, store.CheckBackupDir(dir)
	}
	dir := os.Getenv(backupDirEnv)
	if dir == "" {
		return "", errNoBackupDir
	}
	var dirErr *store.BackupDirError
	if err := store.CheckBackupDir(dir); errors.As(err, &dirErr) {
		return "", errors.New(backupDirEnvProblem(dirErr))
	}
	return dir, nil
}
