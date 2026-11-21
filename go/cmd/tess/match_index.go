package main

import (
	"slices"
	"strings"

	"github.com/ibrahemid/tessera/go/internal/account"
)

// matchIndex answers matchStages for many queries over accounts that do not
// change meanwhile. The exact stages look the query up in maps built once; the
// substring stage scans text lowered once.
type matchIndex struct {
	accts []account.Account
	// states holds the live accounts' maps at 0 and the trashed ones' at 1.
	states [2]exactMatches
	hay    []string
}

// exactMatches maps a key of each exact stage to the ascending positions of
// the accounts it matches.
type exactMatches struct {
	id, handle, name map[string][]int
}

func stateOf(trashed bool) int {
	if trashed {
		return 1
	}
	return 0
}

// newMatchIndex indexes accts, which must not change while the index is used.
func newMatchIndex(accts []account.Account) *matchIndex {
	m := &matchIndex{accts: accts}
	for k := range m.states {
		m.states[k] = exactMatches{id: map[string][]int{}, handle: map[string][]int{}, name: map[string][]int{}}
	}
	for i, a := range accts {
		e := &m.states[stateOf(a.Trashed())]
		if a.ID != "" {
			e.id[a.ID] = append(e.id[a.ID], i)
		}
		if a.Handle != "" {
			e.handle[a.Handle] = append(e.handle[a.Handle], i)
		}
		issuer, name := strings.ToLower(a.Issuer), strings.ToLower(a.Account)
		e.name[issuer] = append(e.name[issuer], i)
		if name != issuer {
			e.name[name] = append(e.name[name], i)
		}
	}
	return m
}

// match returns what matchStages(m.accts, query, trashed) returns.
func (m *matchIndex) match(query string, trashed bool) []int {
	e := &m.states[stateOf(trashed)]
	q := strings.ToLower(query)
	for _, found := range [][]int{e.id[query], e.handle[q], e.name[q]} {
		if len(found) > 0 {
			return slices.Clone(found)
		}
	}
	if m.hay == nil {
		m.hay = make([]string, len(m.accts))
		for i, a := range m.accts {
			m.hay[i] = strings.ToLower(a.Handle + " " + a.Issuer + " " + a.Account)
		}
	}
	var idxs []int
	for i, h := range m.hay {
		if m.accts[i].Trashed() == trashed && strings.Contains(h, q) {
			idxs = append(idxs, i)
		}
	}
	return idxs
}
