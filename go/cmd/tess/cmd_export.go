package main

import (
	"errors"
	"fmt"
	"io/fs"
	"os"
	"path/filepath"
	"slices"
	"strings"

	"github.com/ibrahemid/tessera/go/internal/account"
	"github.com/ibrahemid/tessera/go/internal/base32x"
	"github.com/ibrahemid/tessera/go/internal/exporters"
	"github.com/ibrahemid/tessera/go/internal/otpauth"
	"github.com/ibrahemid/tessera/go/internal/qr"
	"github.com/ibrahemid/tessera/go/internal/store"
	"github.com/ibrahemid/tessera/go/internal/ui"
	"github.com/spf13/cobra"
)

func newExportCmd() *cobra.Command {
	var (
		asURI    bool
		asSecret bool
		filePath string
		qrDir    string
		format   string
		outPath  string
		force    bool
	)
	cmd := &cobra.Command{
		Use:   "export [query]",
		Short: "Export accounts as otpauth URIs, base32 secrets, QR images, another app's export, or an encrypted vault copy",
		Long: `Export account data. All output except --file holds secrets in cleartext:

  tess export --uri                 # all accounts as otpauth:// URIs (bulk backup / migrate)
  tess export --uri github          # one account's otpauth URI
  tess export --secret github       # just the base32 secret (the raw key)
  tess export --qr ./qrcodes        # a QR PNG per account (scan into a phone)
  tess export --qr ./qrcodes github # one account's QR PNG
  tess export --file backup.json    # an encrypted copy of the whole vault (safe to store)
  tess export --format aegis        # the vault in another app's export format, on stdout
  tess export --format aegis --out aegis.json          # ... or written to a file
  tess export --format google-migration --out ./qr     # transfer QR codes for Google Authenticator

Trashed accounts, and accounts of a type this version does not support, are
left out, except by --file, which copies the whole vault.
Files are written readable by you only, and an existing file is replaced only
with --force.

Formats for --format:
`,
		Args:              cobra.MaximumNArgs(1),
		ValidArgsFunction: completeFirstArg,
		RunE: func(cmd *cobra.Command, args []string) error {
			if err := checkExportModes(asURI, asSecret, qrDir, filePath, format); err != nil {
				return err
			}
			if filePath != "" {
				return exportEncrypted(cmd, filePath, force)
			}
			if !asURI && !asSecret && qrDir == "" && format == "" {
				return fmt.Errorf("use --uri, --secret, --qr, --file, or --format (see `tess export --help`)")
			}
			s, err := openSession()
			if err != nil {
				return err
			}
			defer s.close()
			accts := account.Live(s.accounts)
			if len(args) == 1 {
				idx, err := s.single(cmd, args[0])
				if err != nil {
					return err
				}
				if err := otpauth.CheckType(s.accounts[idx]); err != nil {
					return err
				}
				accts = s.accounts[idx : idx+1]
			}
			if format != "" {
				return exportFormat(cmd, accts, format, outPath, force)
			}
			known, unknown := exporters.LeaveOutUnknownTypes(accts)
			if len(known) == 0 && len(unknown) > 0 {
				reportSkipped(cmd, unknown)
				return errEveryAccountLeftOut
			}
			if qrDir != "" {
				if err := exportQR(cmd, known, qrDir, force); err != nil {
					return err
				}
				reportSkipped(cmd, unknown)
				return nil
			}
			lines := make([]string, len(known))
			for i, a := range known {
				if asSecret {
					lines[i] = base32x.EncodeNoPad(a.Secret)
				} else if lines[i], err = otpauth.Format(a); err != nil {
					return err
				}
			}
			for _, line := range lines {
				out(cmd, "%s", line)
			}
			reportSkipped(cmd, unknown)
			return nil
		},
	}
	cmd.Long = strings.Replace(cmd.Long, "Formats for --format:\n", "Formats for --format:\n"+formatHelpLines(), 1)
	cmd.Flags().BoolVar(&asURI, "uri", false, "print otpauth:// URIs (secrets in cleartext)")
	cmd.Flags().BoolVar(&asSecret, "secret", false, "print only the base32 secret(s) (cleartext)")
	cmd.Flags().StringVar(&qrDir, "qr", "", "write a QR PNG per account to this directory (cleartext secrets)")
	cmd.Flags().StringVar(&filePath, "file", "", "write an encrypted copy of the vault to this path")
	cmd.Flags().StringVar(&format, "format", "", "rewrite the vault as another app's export: "+strings.Join(exporters.Names(), ", "))
	cmd.Flags().StringVar(&outPath, "out", "", "where --format writes: a file, or a directory for multi-file formats (default stdout)")
	cmd.Flags().BoolVar(&force, "force", false, "replace files that already exist (--file, --qr and --out)")
	return cmd
}

// errEveryAccountLeftOut reports an export in which no account was left to
// write once those of a type this version does not support were left out.
var errEveryAccountLeftOut = errors.New("nothing to export: every account was left out")

// exportExistsError reports an export destination that already exists.
type exportExistsError struct {
	path string
}

func (e *exportExistsError) Error() string {
	return fmt.Sprintf("%s already exists; pass --force to replace it", e.path)
}

func (e *exportExistsError) Unwrap() error { return fs.ErrExist }

// exportFile is one cleartext file an export writes.
type exportFile struct {
	path string
	data []byte
}

// writeSecretFiles writes every file owner-only through a temporary file.
// Without force, it checks every destination first so a refused run writes
// nothing.
func writeSecretFiles(cmd *cobra.Command, files []exportFile, force bool) error {
	if !force {
		for _, f := range files {
			if _, err := os.Lstat(f.path); err == nil {
				return &exportExistsError{path: f.path}
			} else if !errors.Is(err, fs.ErrNotExist) {
				return fmt.Errorf("check %q: %w", f.path, err)
			}
		}
	}
	for _, f := range files {
		if err := store.WriteSecretFile(f.path, f.data, force); err != nil {
			if errors.Is(err, fs.ErrExist) {
				return &exportExistsError{path: f.path}
			}
			return fmt.Errorf("write %q: %w", f.path, err)
		}
		out(cmd, "Wrote %s", ui.Sanitize(f.path))
	}
	return nil
}

// formatHelpLines renders one help line per registered export format so the
// help text cannot drift from the registry.
func formatHelpLines() string {
	var b strings.Builder
	width := 0
	for _, name := range exporters.Names() {
		width = max(width, len(name))
	}
	for _, e := range exporters.All() {
		fmt.Fprintf(&b, "  %s  %s\n", padRight(e.Name(), width), e.Description())
	}
	return b.String()
}

// checkExportModes enforces that exactly one output mode is asked for. --format
// rewrites the whole vault in another app's shape and cannot be combined with
// the per-account or whole-vault modes.
func checkExportModes(asURI, asSecret bool, qrDir, filePath, format string) error {
	n := 0
	for _, on := range []bool{asURI, asSecret, qrDir != "", filePath != "", format != ""} {
		if on {
			n++
		}
	}
	if n > 1 {
		return fmt.Errorf("use exactly one of --uri, --secret, --qr, --file, --format")
	}
	return nil
}

// exportFormat renders accounts in another app's export format. Everything is
// rendered and checked before anything is written, so a rejected run leaves no
// partial file behind.
func exportFormat(cmd *cobra.Command, accts []account.Account, format, outPath string, force bool) error {
	e, ok := exporters.Lookup(format)
	if !ok {
		return fmt.Errorf("unknown format %q: use one of %s", format, strings.Join(exporters.Names(), ", "))
	}
	files, skipped, err := e.Render(accts)
	if err != nil {
		return err
	}
	if len(files) == 0 {
		reportSkipped(cmd, skipped)
		if slices.ContainsFunc(skipped, func(s exporters.Skipped) bool { return s.Kind == exporters.SkipUnknownType }) {
			return errEveryAccountLeftOut
		}
		return fmt.Errorf("nothing to export: %s cannot store any of these accounts", e.Name())
	}
	if outPath == "" {
		if e.MultiFile() {
			return fmt.Errorf("--format %s writes several files; pass --out <directory>", e.Name())
		}
		// A rendered image cannot be piped through the text output path.
		if isBinaryFile(files[0].Name) {
			return fmt.Errorf("--format %s writes image files; pass --out <directory>", e.Name())
		}
		fmt.Fprint(cmd.OutOrStdout(), string(files[0].Data))
		reportSkipped(cmd, skipped)
		return nil
	}
	if err := writeExportFiles(cmd, files, outPath, e.MultiFile(), force); err != nil {
		return err
	}
	reportSkipped(cmd, skipped)
	return nil
}

// writeExportFiles puts the rendered files at outPath. outPath is a directory
// when the format can render several files, when it ends in a separator, or
// when it already exists as one; otherwise it is the single file to write.
// multi is a property of the format rather than of this run: a batching format
// that happened to render one file still writes into a directory, so a small
// vault does not turn --out ./qr into an extensionless PNG.
func writeExportFiles(cmd *cobra.Command, files []exporters.File, outPath string, multi, force bool) error {
	asDir := multi || strings.HasSuffix(outPath, string(os.PathSeparator))
	if info, err := os.Stat(outPath); err == nil && info.IsDir() {
		asDir = true
	}
	if !asDir {
		return writeSecretFiles(cmd, []exportFile{{path: outPath, data: files[0].Data}}, force)
	}
	dir := strings.TrimSuffix(outPath, string(os.PathSeparator))
	if err := store.MkdirPrivate(dir); err != nil {
		return fmt.Errorf("create %q: %w", dir, err)
	}
	dst := make([]exportFile, len(files))
	for i, f := range files {
		dst[i] = exportFile{path: filepath.Join(dir, f.Name), data: f.Data}
	}
	return writeSecretFiles(cmd, dst, force)
}

// reportSkipped lists the accounts the format could not carry. It goes to
// stderr so it never lands in a piped export file.
func reportSkipped(cmd *cobra.Command, skipped []exporters.Skipped) {
	for _, s := range skipped {
		errOut(cmd, "Skipped %s: %s", ui.Sanitize(s.Label), ui.Sanitize(s.Reason))
	}
}

func isBinaryFile(name string) bool {
	return imageExts[strings.ToLower(filepath.Ext(name))]
}

func exportQR(cmd *cobra.Command, accts []account.Account, dir string, force bool) error {
	files := make([]exportFile, len(accts))
	for i, a := range accts {
		link, err := otpauth.Format(a)
		if err != nil {
			return err
		}
		png, err := qr.EncodePNGBytes(link, 512)
		if err != nil {
			return err
		}
		files[i] = exportFile{path: filepath.Join(dir, qrFileName(a, i)), data: png}
	}
	if err := store.MkdirPrivate(dir); err != nil {
		return fmt.Errorf("create %q: %w", dir, err)
	}
	return writeSecretFiles(cmd, files, force)
}

// qrFileName builds a filesystem-safe PNG name from an account, falling back to
// an index so two similar accounts don't collide. The name has no path
// separator and never starts with a dot.
func qrFileName(a account.Account, i int) string {
	repl := func(r rune) rune {
		switch r {
		case '/', '\\', ':', '*', '?', '"', '<', '>', '|', ' ':
			return '_'
		}
		return r
	}
	base := strings.Map(repl, strings.TrimSpace(ui.Sanitize(a.Issuer+"-"+a.Account)))
	base = strings.Trim(base, "-.")
	if base == "" {
		base = fmt.Sprintf("account-%d", i+1)
	}
	return base + fmt.Sprintf("-%d.png", i+1)
}

// exportEncrypted writes the vault envelope as it is on disk to dst, owner-only
// through a temporary file. An existing dst is replaced only with force.
func exportEncrypted(cmd *cobra.Command, dst string, force bool) error {
	path, err := store.Resolve(vaultPath)
	if err != nil {
		return err
	}
	env, err := store.Load(path)
	if err != nil {
		return err
	}
	data, err := env.Marshal()
	if err != nil {
		return fmt.Errorf("encode the vault copy: %w", err)
	}
	if err := store.WriteSecretFile(dst, data, force); err != nil {
		if errors.Is(err, fs.ErrExist) {
			return &exportExistsError{path: dst}
		}
		return fmt.Errorf("write %q: %w", dst, err)
	}
	out(cmd, "Wrote encrypted vault copy to %s", ui.Sanitize(dst))
	return nil
}
