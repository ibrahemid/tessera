package main

import (
	"math/rand/v2"
	"slices"
	"strings"
	"testing"

	"github.com/ibrahemid/tessera/go/internal/account"
)

func TestMatchIndexAgreesWithMatchStages(t *testing.T) {
	rng := rand.New(rand.NewPCG(7, 11))
	pick := func(from []string) string { return from[rng.IntN(len(from))] }
	ids := []string{"", "a1", "a2", "A1", "b-3", "dup"}
	handles := []string{"", "git", "git2", "Git", "mail", "straße", "dup"}
	names := []string{"", "GitHub", "github", "Mail", "me@example.com", "Straße", "STRASSE", "İstanbul", "Ωmega", "dup", "git hub"}

	accts := make([]account.Account, 120)
	for i := range accts {
		accts[i] = account.Account{ID: pick(ids), Handle: pick(handles), Issuer: pick(names), Account: pick(names)}
		if rng.IntN(3) == 0 {
			accts[i].DeletedAt = 1
		}
	}

	queries := []string{"", " ", "zzz", "GIT", "Hub", "@", "ss", "ß", "i̇stanbul", "İSTANBUL", "ωMEGA", "git hub", "dup"}
	for _, a := range accts {
		for _, f := range []string{a.ID, a.Handle, a.Issuer, a.Account} {
			queries = append(queries, f, strings.ToUpper(f))
			if r := []rune(f); len(r) > 1 {
				queries = append(queries, string(r[1:]), string(r[:len(r)-1]))
			}
		}
	}

	m := newMatchIndex(accts)
	for _, q := range queries {
		for _, trashed := range []bool{false, true} {
			want := matchStages(accts, q, trashed)
			got := m.match(q, trashed)
			if !slices.Equal(got, want) {
				t.Fatalf("match(%q, trashed=%v) = %v, matchStages = %v", q, trashed, got, want)
			}
			for k := range got {
				got[k] = -1
			}
			if again := m.match(q, trashed); !slices.Equal(again, want) {
				t.Fatalf("match(%q, trashed=%v) after the caller changed its result = %v, want %v", q, trashed, again, want)
			}
		}
	}
}
