package main

import (
	"bytes"
	"encoding/json"
	"os"
	"path/filepath"
	"strings"
	"testing"

	"github.com/ibrahemid/tessera/go/internal/account"
)

const qrCapKey = "ZB573K4APD63E6RLD3WAHI3QFZ35RLEP"

func qrKeys(n int) string {
	return strings.Repeat(qrCapKey+"\n", n)
}

func TestParseQRPayloadsCapsTheImage(t *testing.T) {
	half := account.MaxPerInput / 2
	payloads := []string{"junk", qrKeys(half), qrKeys(half), qrKeys(1), "junk"}
	accts, problems := parseQRPayloads(payloads, qrSource("codes.png", len(payloads)), true)
	if accts != nil || problems.unlisted != 0 || len(problems.listed) != 1 {
		t.Fatalf("accounts=%d problems=%+v", len(accts), problems)
	}
	want := importProblem{"codes.png (QR 4) line 1", "input has more than 100000 accounts"}
	if problems.listed[0] != want {
		t.Fatalf("problem %+v, want %+v", problems.listed[0], want)
	}

	accts, problems = parseQRPayloads(payloads[:3], qrSource("codes.png", 3), false)
	if len(accts) != account.MaxPerInput || problems.count() != 1 || problems.listed[0].source != "codes.png (QR 1)" {
		t.Fatalf("at the cap: accounts=%d problems=%+v", len(accts), problems)
	}
}

func TestProblemListAddListKeepsTheListedCap(t *testing.T) {
	var a, b problemList
	for range maxListedProblems - 1 {
		a.add(importProblem{"a", "x"})
	}
	b.add(importProblem{"b", "y"})
	b.add(importProblem{"b", "z"})
	b.unlisted = 5
	a.addList(b)
	if len(a.listed) != maxListedProblems || a.listed[maxListedProblems-1].reason != "y" || a.unlisted != 6 {
		t.Fatalf("listed=%d unlisted=%d", len(a.listed), a.unlisted)
	}
}

func TestImportJSONReportsAFileOverTheCap(t *testing.T) {
	path := sealGitHubVault(t)
	before, err := os.ReadFile(path)
	if err != nil {
		t.Fatal(err)
	}
	src := filepath.Join(t.TempDir(), "keys.txt")
	if err := os.WriteFile(src, []byte(qrKeys(account.MaxPerInput+1)), 0o600); err != nil {
		t.Fatal(err)
	}
	stdout, _, _ := runRootStreams(t, "import", src, "--json")
	var report importReport
	if err := json.Unmarshal([]byte(stdout), &report); err != nil {
		t.Fatalf("not JSON: %v\n%s", err, stdout)
	}
	want := importItem{Status: "failed", Source: src + " line 100001", Reason: "input has more than 100000 accounts"}
	if report.Added != 0 || report.Failed != 1 || len(report.Items) != 1 || report.Items[0] != want {
		t.Fatalf("report %+v", report)
	}
	after, err := os.ReadFile(path)
	if err != nil {
		t.Fatal(err)
	}
	if !bytes.Equal(before, after) {
		t.Fatal("the vault changed")
	}
}
