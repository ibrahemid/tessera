package main

import (
	"bytes"
	"crypto/rand"
	"errors"
	"os"
	"path/filepath"
	"slices"
	"strings"
	"testing"

	"github.com/ibrahemid/tessera/go/internal/account"
	"github.com/ibrahemid/tessera/go/internal/base32x"
	"github.com/ibrahemid/tessera/go/internal/exporters"
	"github.com/ibrahemid/tessera/go/internal/otpauth"
	"github.com/ibrahemid/tessera/go/internal/store"
	"github.com/ibrahemid/tessera/go/internal/vault"
	"golang.org/x/crypto/chacha20poly1305"
)

const skippedOktaLine = `Skipped Okta (push): unknown type "future-otp"; update Tessera to export it` + "\n"

func futureAccount() account.Account {
	a := totp("f", "Okta", "push", 2)
	a.Type = "future-otp"
	a.Folder = "Later"
	a.Handle = "okta"
	return a
}

// sealAsWritten seals accts at path as a newer Tessera would, without the
// validation vault.Seal applies, so a type this build does not know gets in.
func sealAsWritten(t *testing.T, path string, accts []account.Account) {
	t.Helper()
	env, err := vault.Seal(nil, "testpass123")
	if err != nil {
		t.Fatal(err)
	}
	dek, err := env.UnwrapDEK("testpass123")
	if err != nil {
		t.Fatal(err)
	}
	plain, err := account.CanonicalJSON(accts)
	if err != nil {
		t.Fatal(err)
	}
	aead, err := chacha20poly1305.NewX(dek)
	if err != nil {
		t.Fatal(err)
	}
	nonce := make([]byte, aead.NonceSize())
	if _, err := rand.Read(nonce); err != nil {
		t.Fatal(err)
	}
	env.Payload.Nonce, env.Payload.CT = nonce, aead.Seal(nil, nonce, plain, nil)
	env.Version = account.FormatVersion(accts)
	if err := store.Save(path, env); err != nil {
		t.Fatal(err)
	}
}

// sealWithFuture seals a TOTP account and, before it in vault order, one of a
// type this build does not know.
func sealWithFuture(t *testing.T) (string, account.Account) {
	t.Helper()
	path := withVault(t)
	known := handled("a", "ACME", "x", "acme")
	sealAsWritten(t, path, []account.Account{futureAccount(), known})
	return path, known
}

func TestExportLeavesOutAnUnknownTypeInEveryMode(t *testing.T) {
	_, known := sealWithFuture(t)
	link, err := otpauth.Format(known)
	if err != nil {
		t.Fatal(err)
	}
	for _, tc := range []struct {
		flag, want string
	}{{"--uri", link + "\n"}, {"--secret", base32x.EncodeNoPad(known.Secret) + "\n"}} {
		stdout, stderr, err := runRootStreams(t, "export", tc.flag)
		if err != nil || stdout != tc.want || stderr != skippedOktaLine {
			t.Errorf("export %s: err %v\nstdout %q\nstderr %q", tc.flag, err, stdout, stderr)
		}
	}

	dir := filepath.Join(t.TempDir(), "qr")
	stdout, stderr, err := runRootStreams(t, "export", "--qr", dir)
	if err != nil || stderr != skippedOktaLine {
		t.Fatalf("export --qr: err %v stderr %q", err, stderr)
	}
	if names := dirEntries(t, dir); len(names) != 1 || !strings.HasPrefix(names[0], "ACME-x-1") || strings.Count(stdout, "Wrote ") != 1 {
		t.Fatalf("export --qr wrote %v, stdout %q", names, stdout)
	}

	for _, name := range exporters.Names() {
		out := filepath.Join(t.TempDir(), name)
		stdout, stderr, err := runRootStreams(t, "export", "--format", name, "--out", out+string(os.PathSeparator))
		if err != nil || !strings.HasSuffix(stderr, skippedOktaLine) || strings.Count(stderr, "Okta") != 1 {
			t.Errorf("export --format %s: err %v stderr %q", name, err, stderr)
			continue
		}
		if strings.Contains(stdout, "Okta") {
			t.Errorf("export --format %s: stdout %q", name, stdout)
		}
		for _, f := range dirEntries(t, out) {
			data, err := os.ReadFile(filepath.Join(out, f))
			if err != nil {
				t.Fatal(err)
			}
			if bytes.Contains(data, []byte("Okta")) || bytes.Contains(data, []byte("Later")) {
				t.Errorf("export --format %s: %s carries the account of unknown type", name, f)
			}
		}
	}
}

func TestExportOfOnlyUnknownTypesWritesNothing(t *testing.T) {
	path := withVault(t)
	sealAsWritten(t, path, []account.Account{futureAccount()})
	runs := [][]string{{"--uri"}, {"--secret"}, {"--qr", filepath.Join(t.TempDir(), "qr")}}
	for _, name := range exporters.Names() {
		runs = append(runs, []string{"--format", name, "--out", filepath.Join(t.TempDir(), name) + string(os.PathSeparator)})
	}
	for _, args := range runs {
		stdout, stderr, err := runRootStreams(t, append([]string{"export"}, args...)...)
		want := skippedOktaLine + "error: " + errEveryAccountLeftOut.Error() + "\n"
		if !errors.Is(err, errEveryAccountLeftOut) || stdout != "" || stderr != want {
			t.Errorf("export %v: err %v\nstdout %q\nstderr %q", args, err, stdout, stderr)
		}
		if out := args[len(args)-1]; strings.HasPrefix(out, string(os.PathSeparator)) {
			if _, err := os.Stat(out); !errors.Is(err, os.ErrNotExist) {
				t.Errorf("export %v created %s", args, out)
			}
		}
	}
}

func TestExportNamingAnUnknownTypeFails(t *testing.T) {
	sealWithFuture(t)
	runs := [][]string{{"--uri"}, {"--secret"}, {"--qr", filepath.Join(t.TempDir(), "qr")}}
	for _, name := range exporters.Names() {
		runs = append(runs, []string{"--format", name, "--out", filepath.Join(t.TempDir(), name) + string(os.PathSeparator)})
	}
	want := `error: account "f": unknown type "future-otp"; update Tessera to export it` + "\n"
	for _, args := range runs {
		stdout, stderr, err := runRootStreams(t, append([]string{"export", "okta"}, args...)...)
		var unknown *otpauth.UnknownTypeError
		if !errors.As(err, &unknown) || stdout != "" || stderr != want {
			t.Errorf("export okta %v: err %v\nstdout %q\nstderr %q", args, err, stdout, stderr)
		}
		if out := args[len(args)-1]; strings.HasPrefix(out, string(os.PathSeparator)) {
			if _, err := os.Stat(out); !errors.Is(err, os.ErrNotExist) {
				t.Errorf("export okta %v created %s", args, out)
			}
		}
	}
}

func TestExportFileKeepsAnUnknownType(t *testing.T) {
	sealWithFuture(t)
	dst := filepath.Join(t.TempDir(), "copy.json")
	if _, stderr, err := runRootStreams(t, "export", "--file", dst); err != nil || stderr != "" {
		t.Fatalf("export --file: err %v stderr %q", err, stderr)
	}
	env, err := store.Load(dst)
	if err != nil {
		t.Fatal(err)
	}
	accts, err := env.Open("testpass123")
	if err != nil {
		t.Fatal(err)
	}
	i := slices.IndexFunc(accts, func(a account.Account) bool { return a.ID == "f" })
	if i < 0 || accts[i].Type != "future-otp" || accts[i].Folder != "Later" {
		t.Fatalf("the vault copy lost the account of unknown type: %+v", accts)
	}
}

func TestShowRefusesALinkForAnUnknownType(t *testing.T) {
	sealWithFuture(t)
	stubTTY(t, true)
	want := `error: account "f": unknown type "future-otp"; update Tessera to export it` + "\n"
	for _, flag := range []string{"--uri", "--qr"} {
		stdout, stderr, err := runRootStreams(t, "show", "okta", flag)
		var unknown *otpauth.UnknownTypeError
		if !errors.As(err, &unknown) || stdout != "" || stderr != want {
			t.Errorf("show okta %s: err %v\nstdout %q\nstderr %q", flag, err, stdout, stderr)
		}
	}
	stdout, _, err := runRootStreams(t, "show", "okta")
	if err != nil || !strings.Contains(stdout, "future-otp") {
		t.Fatalf("show okta: err %v stdout %q", err, stdout)
	}
}

func TestShowRefusesTheSetupKeyOfAnUnknownType(t *testing.T) {
	for _, tc := range []struct {
		typ  account.Type
		want string
	}{
		{"future-otp", `error: account "f": unknown type "future-otp"; update Tessera to export it` + "\n"},
		{"", `error: account "f": unknown type ""; update Tessera to export it` + "\n"},
		{"TOTP", `error: account "f": unknown type "TOTP"; update Tessera to export it` + "\n"},
		{" totp ", `error: account "f": unknown type " totp "; update Tessera to export it` + "\n"},
	} {
		path := withVault(t)
		a := futureAccount()
		a.Type = tc.typ
		known := handled("a", "ACME", "x", "acme")
		sealAsWritten(t, path, []account.Account{a, known})
		for _, args := range [][]string{{"--secret"}, {"--secret", "--uri"}} {
			stdout, stderr, err := runRootStreams(t, append([]string{"show", "okta"}, args...)...)
			var unknown *otpauth.UnknownTypeError
			if !errors.As(err, &unknown) || stdout != "" || stderr != tc.want {
				t.Errorf("type %q, show okta %v: err %v\nstdout %q\nstderr %q", tc.typ, args, err, stdout, stderr)
			}
		}
		stdout, stderr, err := runRootStreams(t, "show", "okta", "--secret", "--json")
		if !errors.Is(err, errShowJSONSecret) || stdout != "" || stderr != "error: "+errShowJSONSecret.Error()+"\n" {
			t.Errorf("type %q, show okta --secret --json: err %v\nstdout %q\nstderr %q", tc.typ, err, stdout, stderr)
		}
		stdout, _, err = runRootStreams(t, "show", "acme", "--secret")
		if want := "secret     " + base32x.EncodeNoPad(known.Secret) + "\n"; err != nil || !strings.HasSuffix(stdout, want) {
			t.Errorf("type %q, show acme --secret: err %v stdout %q", tc.typ, err, stdout)
		}
	}
}
