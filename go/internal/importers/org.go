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

// groupTable holds each distinct cleaned group name of one input once.
// Accounts pick names by slot, so a name shared by many accounts is cleaned,
// hashed and compared once per input instead of once per account.
type groupTable struct {
	names  []string
	slots  map[string]int
	stamps []int
	stamp  int
	picked []int
}

func newGroupTable() *groupTable {
	return &groupTable{slots: map[string]int{}}
}

// slot returns the slot of a cleaned, non-empty name, adding it when new.
func (t *groupTable) slot(name string) int {
	if s, ok := t.slots[name]; ok {
		return s
	}
	s := len(t.names)
	t.names = append(t.names, name)
	t.stamps = append(t.stamps, 0)
	t.slots[name] = s
	return s
}

// indexGroups maps each group id in raw to the slot of its cleaned name. A
// later row with the same id replaces an earlier one, and a name that cleans
// to empty leaves its id naming no group.
func indexGroups[G groupObject](t *groupTable, raw json.RawMessage) map[string]int {
	idx := map[string]int{}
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
		if name = account.CleanText(name); name == "" {
			delete(idx, id)
			continue
		}
		idx[id] = t.slot(name)
	}
	return idx
}

// begin starts the group list of the next account.
func (t *groupTable) begin() {
	t.stamp++
	t.picked = t.picked[:0]
}

func (t *groupTable) pick(s int) {
	if t.stamps[s] != t.stamp {
		t.stamps[s] = t.stamp
		t.picked = append(t.picked, s)
	}
}

// pickID picks the group whose id is the JSON string raw, if idx has it.
func (t *groupTable) pickID(idx map[string]int, raw json.RawMessage) {
	id, ok := rawString(raw)
	if !ok {
		return
	}
	if s, ok := idx[id]; ok {
		t.pick(s)
	}
}

// pickIDs picks the groups whose ids are the JSON strings in the array raw.
func (t *groupTable) pickIDs(idx map[string]int, raw json.RawMessage) {
	for e := range rawElems(raw) {
		t.pickID(idx, e)
	}
}

// pickName picks a cleaned name given inline rather than by id.
func (t *groupTable) pickName(name string) {
	if name != "" {
		t.pick(t.slot(name))
	}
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

// place puts the groups picked since begin, in the order first picked, in a
// folder and tags, sharing each name with every account in its group.
func (t *groupTable) place() (folder string, tags []string) {
	switch len(t.picked) {
	case 0:
		return "", nil
	case 1:
		return t.names[t.picked[0]], nil
	}
	tags = make([]string, len(t.picked)-1)
	for i, s := range t.picked[1:] {
		tags[i] = t.names[s]
	}
	return t.names[t.picked[0]], tags
}
