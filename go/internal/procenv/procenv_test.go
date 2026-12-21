package procenv

import (
	"runtime"
	"slices"
	"testing"
)

func TestFilterDropsPassphraseVariables(t *testing.T) {
	in := []string{
		"PATH=/usr/bin",
		"TESSERA_PASSPHRASE=hunter2",
		"TESSERA_NEW_PASSPHRASE=next",
		"TESSERA_MERGE_PASSPHRASE=other",
		"TESSERA_VAULT=/tmp/v.json",
		"TESSERA_PASSPHRASE_HINT=kept",
		"EMPTY=",
	}
	want := []string{
		"PATH=/usr/bin",
		"TESSERA_VAULT=/tmp/v.json",
		"TESSERA_PASSPHRASE_HINT=kept",
		"EMPTY=",
	}
	if got := Filter(in); !slices.Equal(got, want) {
		t.Fatalf("Filter = %q, want %q", got, want)
	}
}

func TestChildOmitsPassphraseFromProcessEnvironment(t *testing.T) {
	t.Setenv("TESSERA_PASSPHRASE", "hunter2")
	t.Setenv("TESSERA_VAULT", "/tmp/v.json")
	env := Child()
	if slices.Contains(env, "TESSERA_PASSPHRASE=hunter2") {
		t.Fatal("Child kept TESSERA_PASSPHRASE")
	}
	if !slices.Contains(env, "TESSERA_VAULT=/tmp/v.json") {
		t.Fatal("Child dropped TESSERA_VAULT")
	}
}

var mixedCaseEnv = []string{
	"PATH=/usr/bin",
	"tessera_passphrase=hunter2",
	"Tessera_New_Passphrase=next",
	"TESSERA_merge_PASSPHRASE=other",
	"TESSERA_PASSPHRASE=exact",
	"tessera_passphrase_hint=kept",
}

func TestFilterFoldsCaseWhenAsked(t *testing.T) {
	want := []string{"PATH=/usr/bin", "tessera_passphrase_hint=kept"}
	if got := filter(mixedCaseEnv, true); !slices.Equal(got, want) {
		t.Fatalf("filter(fold) = %q, want %q", got, want)
	}
}

func TestFilterMatchesExactCaseWhenAsked(t *testing.T) {
	want := []string{
		"PATH=/usr/bin",
		"tessera_passphrase=hunter2",
		"Tessera_New_Passphrase=next",
		"TESSERA_merge_PASSPHRASE=other",
		"tessera_passphrase_hint=kept",
	}
	if got := filter(mixedCaseEnv, false); !slices.Equal(got, want) {
		t.Fatalf("filter(exact) = %q, want %q", got, want)
	}
}

func TestFilterFoldsCaseOnlyOnWindows(t *testing.T) {
	want := filter(mixedCaseEnv, runtime.GOOS == "windows")
	if got := Filter(mixedCaseEnv); !slices.Equal(got, want) {
		t.Fatalf("Filter on %s = %q, want %q", runtime.GOOS, got, want)
	}
}
