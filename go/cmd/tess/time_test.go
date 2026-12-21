//go:build !race

package main

import (
	"fmt"
	"io"
	"slices"
	"strings"
	"testing"

	"github.com/ibrahemid/tessera/go/internal/account"
	"github.com/ibrahemid/tessera/go/internal/timetest"
	"github.com/spf13/cobra"
)

// bulkCount is the small account count of a growth case; the large one is
// eight times it.
const bulkCount = 2000

// bulkAccounts returns n distinct valid live accounts with handles.
func bulkAccounts(n, from int) []account.Account {
	accts := make([]account.Account, n)
	for k := range accts {
		i := from + k
		accts[k] = account.Account{ID: fmt.Sprintf("%08d-0000-4000-8000-000000000000", i), Type: account.TOTP,
			Issuer: fmt.Sprintf("Service %d", i), Account: fmt.Sprintf("user%d@example.com", i),
			Handle: fmt.Sprintf("service-%d", i), Secret: []byte(fmt.Sprintf("%020d", i)),
			Algorithm: "SHA1", Digits: 6, Period: 30, CreatedAt: 1, UpdatedAt: 1}
	}
	return accts
}

func discardCmd() *cobra.Command {
	cmd := &cobra.Command{}
	cmd.SetOut(io.Discard)
	cmd.SetErr(io.Discard)
	return cmd
}

// assertBulkLinear times fn on inputs of bulkCount and eight times as many
// units, each built once by build.
func assertBulkLinear[T any](t *testing.T, unit string, build func(n int) T, fn func(T)) {
	t.Helper()
	inputs := [2]T{build(bulkCount), build(8 * bulkCount)}
	timetest.AssertSubquadratic(t, bulkCount, 8*bulkCount, unit, func(isLarge bool) {
		if isLarge {
			fn(inputs[1])
			return
		}
		fn(inputs[0])
	})
}

type importReportInput struct {
	s      *session
	merged mergeResult
}

func TestImportReportTimeGrowsLinearly(t *testing.T) {
	build := func(n int) importReportInput {
		s := &session{accounts: bulkAccounts(n, 0)}
		imported := bulkAccounts(n, n)
		for i := range imported {
			imported[i].ID, imported[i].Handle = "", ""
		}
		merged := mergeAccountsDetailed(s, imported)
		if len(merged.added) != n {
			t.Fatalf("added %d of %d", len(merged.added), n)
		}
		account.AssignHandles(s.accounts)
		return importReportInput{s, merged}
	}
	for _, asJSON := range []bool{false, true} {
		t.Run(fmt.Sprintf("json=%v", asJSON), func(t *testing.T) {
			assertBulkLinear(t, "accounts", build, func(in importReportInput) {
				reportImport(discardCmd(), in.s, in.merged, problemList{}, asJSON)
			})
		})
	}
}

func TestOrderTimeGrowsLinearly(t *testing.T) {
	assertBulkLinear(t, "accounts", func(n int) []account.Account { return bulkAccounts(n, 0) }, func(accts []account.Account) {
		if idxs := liveDisplayIndices(accts); len(idxs) != len(accts) {
			t.Fatalf("got %d positions for %d accounts", len(idxs), len(accts))
		}
	})
}

func TestPurgeTimeGrowsLinearly(t *testing.T) {
	assertBulkLinear(t, "accounts", func(n int) []account.Account { return bulkAccounts(n, 0) }, func(accts []account.Account) {
		fresh := &session{accounts: accts}
		if err := purgeUnchanged(fresh, accts); err != nil || len(fresh.accounts) != 0 {
			t.Fatalf("err = %v, %d accounts left", err, len(fresh.accounts))
		}
	})
}

func TestDedupeTimeGrowsLinearly(t *testing.T) {
	assertBulkLinear(t, "accounts", func(n int) []account.Account { return bulkAccounts(n, 0) }, func(accts []account.Account) {
		fresh := &session{accounts: slices.Clone(accts)}
		if err := trashExtras(fresh, accts, accts[len(accts)/2:]); err != nil {
			t.Fatal(err)
		}
	})
}

type resolveInput struct {
	s       *session
	queries []string
}

func TestResolveEachTimeGrowsLinearly(t *testing.T) {
	cases := []struct {
		name  string
		scope resolveScope
		query func(a account.Account) string
	}{
		{"handles", liveScope, func(a account.Account) string { return a.Handle }},
		{"ids", liveThenTrashScope, func(a account.Account) string { return a.ID }},
		{"issuers in the Trash", trashScope, func(a account.Account) string { return strings.ToUpper(a.Issuer) }},
	}
	for _, c := range cases {
		t.Run(c.name, func(t *testing.T) {
			build := func(n int) resolveInput {
				accts := bulkAccounts(n, 0)
				queries := make([]string, n)
				for i := range accts {
					if c.scope == trashScope {
						accts[i].DeletedAt = 1
					}
					queries[i] = c.query(accts[i])
				}
				return resolveInput{&session{accounts: accts}, queries}
			}
			assertBulkLinear(t, "queries", build, func(in resolveInput) {
				idxs, err := in.s.resolveEach(discardCmd(), in.queries, c.scope)
				if err != nil || len(idxs) != len(in.queries) {
					t.Fatalf("err = %v, %d of %d resolved", err, len(idxs), len(in.queries))
				}
			})
		})
	}
}

func TestWatchTagsTimeGrowsLinearly(t *testing.T) {
	build := func(n int) string {
		var b strings.Builder
		for i := range n {
			fmt.Fprintf(&b, "tag %d,", i)
		}
		return b.String()
	}
	assertBulkLinear(t, "tags", build, func(text string) {
		_ = parseWatchTags(text)
	})
}
