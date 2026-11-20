package importers

import (
	"bytes"
	"encoding/json"
	"iter"
	"strings"

	"github.com/ibrahemid/tessera/go/internal/account"
)

func rawString(raw json.RawMessage) (string, bool) {
	if len(raw) == 0 || raw[0] != '"' {
		return "", false
	}
	if len(raw) >= 2 && raw[len(raw)-1] == '"' && isPlainASCII(raw[1:len(raw)-1]) {
		return string(raw[1 : len(raw)-1]), true
	}
	var s string
	if json.Unmarshal(raw, &s) != nil {
		return "", false
	}
	return s, true
}

func isPlainASCII(b []byte) bool {
	for _, c := range b {
		if c < 0x20 || c >= 0x80 || c == '\\' || c == '"' {
			return false
		}
	}
	return true
}

func rawIsTrue(raw json.RawMessage) bool {
	return bytes.Equal(raw, []byte("true"))
}

func rawIsPositive(raw json.RawMessage) bool {
	if len(raw) == 0 || raw[0] < '0' || raw[0] > '9' {
		return false
	}
	mantissa, _, _ := strings.Cut(strings.ToLower(string(raw)), "e")
	return strings.ContainsAny(mantissa, "123456789")
}

func rawObject(raw json.RawMessage, v any) bool {
	if len(raw) == 0 || raw[0] != '{' {
		return false
	}
	return json.Unmarshal(raw, v) == nil
}

func rawStrings(raw json.RawMessage) iter.Seq[string] {
	return func(yield func(string) bool) {
		for e := range rawElems(raw) {
			if s, ok := rawString(e); ok && !yield(s) {
				return
			}
		}
	}
}

type groupObject interface {
	idName() (id, name json.RawMessage)
}

type idGroup struct {
	ID   json.RawMessage `json:"id"`
	Name json.RawMessage `json:"name"`
}

func (g idGroup) idName() (json.RawMessage, json.RawMessage) { return g.ID, g.Name }

type uuidGroup struct {
	UUID json.RawMessage `json:"uuid"`
	Name json.RawMessage `json:"name"`
}

func (g uuidGroup) idName() (json.RawMessage, json.RawMessage) { return g.UUID, g.Name }

func indexGroups[G groupObject](raw json.RawMessage) map[string]string {
	idx := map[string]string{}
	var g G
	for e := range rawElems(raw) {
		g = *new(G)
		if !rawObject(e, &g) {
			continue
		}
		idRaw, nameRaw := g.idName()
		id, ok := rawString(idRaw)
		if !ok {
			continue
		}
		name, ok := rawString(nameRaw)
		if !ok {
			continue
		}
		idx[id] = account.CleanText(name)
	}
	return idx
}

func groupName(names []string, idx map[string]string, raw json.RawMessage) []string {
	id, ok := rawString(raw)
	if !ok {
		return names
	}
	if name, ok := idx[id]; ok {
		names = append(names, name)
	}
	return names
}

func groupNames(names []string, idx map[string]string, raw json.RawMessage) []string {
	for e := range rawElems(raw) {
		names = groupName(names, idx, e)
	}
	return names
}

func cleanTags(tags iter.Seq[string]) []string {
	var out []string
	seen := map[string]bool{}
	for t := range tags {
		t = account.CleanText(t)
		if t == "" || seen[t] {
			continue
		}
		seen[t] = true
		out = append(out, t)
	}
	return out
}

// placeGroups puts cleaned group names in a folder and tags, sharing each
// name with every account in its group.
func placeGroups(names []string) (folder string, tags []string) {
	var clean []string
	seen := map[string]bool{}
	for _, n := range names {
		if n == "" || seen[n] {
			continue
		}
		seen[n] = true
		clean = append(clean, n)
	}
	switch len(clean) {
	case 0:
		return "", nil
	case 1:
		return clean[0], nil
	default:
		return clean[0], clean[1:len(clean):len(clean)]
	}
}
