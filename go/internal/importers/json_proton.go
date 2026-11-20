package importers

import (
	"encoding/json"
	"fmt"
	"strings"

	"github.com/ibrahemid/tessera/go/internal/account"
	"github.com/ibrahemid/tessera/go/internal/otpauth"
)

type protonFile struct {
	Entries []protonEntry `json:"entries"`
}

type protonEntry struct {
	Content struct {
		URI       string `json:"uri"`
		EntryType string `json:"entry_type"`
		Name      string `json:"name"`
	} `json:"content"`
	Note string `json:"note"`
}

func parseProton(data []byte) ([]account.Account, error) {
	var f protonFile
	if err := json.Unmarshal(data, &f); err != nil {
		return nil, fmt.Errorf("proton: %w", err)
	}
	out := make([]account.Account, 0, len(f.Entries))
	for _, e := range f.Entries {
		// Every parameter lives in the uri; entry_type only sanity-checks that
		// an entry marked Steam really carries a Steam secret.
		a, ok, err := parseOTPValue(e.Content.URI, "", e.Content.Name)
		if err != nil {
			return nil, fmt.Errorf("proton entry %s: %w", otpauth.QuoteValue(e.Content.Name), err)
		}
		if !ok {
			continue
		}
		if strings.EqualFold(e.Content.EntryType, "Steam") && a.Type != account.Steam {
			return nil, fmt.Errorf("proton entry %s: marked Steam but its uri is not a Steam secret", otpauth.QuoteValue(e.Content.Name))
		}
		a.Note = account.CleanNote(e.Note)
		out = append(out, a)
	}
	return out, nil
}
