package exporters

import (
	"bytes"
	"slices"
	"testing"

	"github.com/ibrahemid/tessera/go/internal/account"
	"github.com/ibrahemid/tessera/go/internal/spectest"
)

func TestEveryRegisteredFormatIsBehindTheUnknownTypeGuard(t *testing.T) {
	for _, e := range All() {
		if _, ok := e.(knownTypesOnly); !ok {
			t.Errorf("%s is registered without the unknown-type guard", e.Name())
		}
	}
}

func TestLeaveOutUnknownTypes(t *testing.T) {
	known := account.Account{ID: "k", Type: account.TOTP, Issuer: "Known", Account: "a"}
	future := account.Account{ID: "f", Type: "future-otp", Issuer: "Okta", Account: "push"}
	blank := account.Account{ID: "b", Issuer: "", Account: "blank"}
	steam := account.Account{ID: "s", Type: account.Steam, Issuer: "Steam", Account: "gaben"}
	kept, skipped := LeaveOutUnknownTypes([]account.Account{known, future, steam, blank})
	if len(kept) != 2 || kept[0].ID != "k" || kept[1].ID != "s" {
		t.Fatalf("kept %+v, want k then s", kept)
	}
	want := []Skipped{
		{Label: "Okta (push)", Reason: `unknown type "future-otp"; update Tessera to export it`, Kind: SkipUnknownType},
		{Label: "blank", Reason: `unknown type ""; update Tessera to export it`, Kind: SkipUnknownType},
	}
	if !slices.Equal(skipped, want) {
		t.Fatalf("skipped %+v, want %+v", skipped, want)
	}
	if kept, skipped := LeaveOutUnknownTypes([]account.Account{known}); len(kept) != 1 || skipped != nil {
		t.Fatalf("all known: kept %+v, skipped %+v", kept, skipped)
	}
}

func TestUnknownTypeOnlyVector(t *testing.T) {
	var v struct {
		Exports struct {
			BatchID         int32 `json:"batch_id"`
			UnknownTypeOnly struct {
				CanonicalJSON string               `json:"canonical_json"`
				Formats       []exportFormatVector `json:"formats"`
			} `json:"unknown_type_only"`
		} `json:"exports"`
	}
	spectest.Load(t, &v)
	w := v.Exports.UnknownTypeOnly
	accts, err := account.ParseCanonicalJSON([]byte(w.CanonicalJSON))
	if err != nil {
		t.Fatalf("parse unknown_type_only canonical_json: %v", err)
	}
	var names []string
	for _, f := range w.Formats {
		names = append(names, f.Format)
	}
	if !slices.Equal(names, Names()) {
		t.Fatalf("unknown_type_only covers %v, want %v", names, Names())
	}
	for _, f := range w.Formats {
		t.Run(f.Format, func(t *testing.T) {
			e, _ := Lookup(f.Format)
			var n int
			var skipped []Skipped
			if f.Format == "google-migration" {
				var codes []MigrationCode
				codes, skipped = MigrationCodes(accts, v.Exports.BatchID)
				n = len(codes)
			} else {
				var files []File
				files, skipped, err = e.Render(accts)
				if err != nil {
					t.Fatalf("render: %v", err)
				}
				n = len(files)
			}
			if n != 0 || len(f.Files) != 0 || len(f.Codes) != 0 {
				t.Fatalf("%d outputs, vector %d files %d codes; want none", n, len(f.Files), len(f.Codes))
			}
			if len(skipped) != len(f.Skipped) || len(skipped) != 1 {
				t.Fatalf("skipped %+v, want %+v", skipped, f.Skipped)
			}
			s, want := skipped[0], f.Skipped[0]
			if s.Label != want.Label || string(s.Kind) != want.Kind || s.Reason != want.Reason {
				t.Fatalf("skipped %+v, want %+v", s, want)
			}
		})
	}
}

func TestUnknownTypeLeavesNoTraceInAnyFormat(t *testing.T) {
	v, accts := loadExportVectors(t)
	i := slices.IndexFunc(accts, func(a account.Account) bool { return a.Type == "future-otp" })
	if i < 0 {
		t.Fatal("the exports vector has no account of unknown type")
	}
	future := accts[i]
	without := slices.Delete(slices.Clone(accts), i, i+1)
	for _, f := range v.Exports.Formats {
		if f.Format == "google-migration" {
			continue
		}
		t.Run(f.Format, func(t *testing.T) {
			e, _ := Lookup(f.Format)
			got, _, err := e.Render(accts)
			if err != nil {
				t.Fatalf("render: %v", err)
			}
			want, _, err := e.Render(without)
			if err != nil {
				t.Fatalf("render without: %v", err)
			}
			if len(got) != len(want) {
				t.Fatalf("%d files, %d without the account", len(got), len(want))
			}
			for j := range got {
				if got[j].Name != want[j].Name || !bytes.Equal(got[j].Data, want[j].Data) {
					t.Fatalf("file %s differs from the export without the account", got[j].Name)
				}
				for _, s := range []string{future.Folder, future.Issuer, future.Account} {
					if bytes.Contains(got[j].Data, []byte(s)) {
						t.Fatalf("file %s carries %q", got[j].Name, s)
					}
				}
			}
		})
	}
}

func TestUnwrappedRenderersRefuseAnUnknownType(t *testing.T) {
	future := account.Account{ID: "f", Type: "future-otp", Issuer: "Okta", Account: "push",
		Secret: []byte("12345678901234567890"), Algorithm: "SHA1", Digits: 6, Period: 30}
	for _, e := range []Exporter{twofasExporter{}, bitwardenExporter{}, protonExporter{}, appleCSVExporter{}} {
		if files, _, err := e.Render([]account.Account{future}); err == nil || files != nil {
			t.Errorf("%s renders an unknown type: %d files, %v", e.Name(), len(files), err)
		}
	}
	codes, skipped := encodeEligible([]account.Account{future})
	if len(codes) != 0 || len(skipped) != 1 || skipped[0].Kind != SkipUnknownType {
		t.Fatalf("google-migration encodes an unknown type: %d entries, %+v", len(codes), skipped)
	}
}
