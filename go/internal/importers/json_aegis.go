package importers

import (
	"bytes"
	"encoding/json"
	"fmt"

	"github.com/ibrahemid/tessera/go/internal/account"
	"github.com/ibrahemid/tessera/go/internal/otpauth"
)

type aegisFile struct {
	Version int             `json:"version"`
	DB      json.RawMessage `json:"db"`
}

type aegisDB struct {
	Entries []aegisEntry    `json:"entries"`
	Groups  json.RawMessage `json:"groups"`
}

type aegisEntry struct {
	Type   string `json:"type"`
	Name   string `json:"name"`
	Issuer string `json:"issuer"`
	Note   string `json:"note"`
	Info   struct {
		Secret  string `json:"secret"`
		Algo    string `json:"algo"`
		Digits  int    `json:"digits"`
		Period  int    `json:"period"`
		Counter int64  `json:"counter"`
	} `json:"info"`
	Groups   json.RawMessage `json:"groups"`
	Group    json.RawMessage `json:"group"`
	Favorite json.RawMessage `json:"favorite"`
}

func parseAegis(data []byte, limit int) ([]account.Account, error) {
	var f aegisFile
	if err := json.Unmarshal(data, &f); err != nil {
		return nil, fmt.Errorf("aegis: %w", err)
	}
	// In an encrypted export "db" is a base64 string, not an object.
	if db := bytes.TrimSpace(f.DB); len(db) > 0 && db[0] == '"' {
		//lint:ignore ST1005 the message starts with a product name
		return nil, fmt.Errorf("Aegis export is encrypted; export with encryption off (Aegis: Settings > Import/Export > Export, untick encryption) and try again")
	}
	var db aegisDB
	sd, err := decodeStream(f.DB, "aegisDB", &db, streamSlice[aegisEntry]())
	if err != nil {
		return nil, fmt.Errorf("aegis db: %w", err)
	}
	table := newGroupTable()
	groups := indexGroups[uuidGroup](table, db.Groups)
	out := newAccountList(limit, streamLen(sd, &db.Entries))
	err = streamEach(sd, &db.Entries, func(e *aegisEntry) error {
		a, err := buildAccount(e.Type, e.Issuer, e.Name, e.Info.Secret,
			e.Info.Algo, e.Info.Digits, e.Info.Period, e.Info.Counter)
		if err != nil {
			return fmt.Errorf("aegis entry %s: %w", otpauth.QuoteValue(e.Name), err)
		}
		a.Note = account.CleanNote(e.Note)
		table.begin()
		table.pickIDs(groups, e.Groups)
		if legacy, ok := rawString(e.Group); ok {
			table.pickName(account.CleanText(legacy))
		}
		a.Folder, a.Tags = table.place()
		a.Pinned = rawIsTrue(e.Favorite)
		return out.add(a)
	})
	if err != nil {
		return nil, err
	}
	return out.accts, nil
}
