package importers

import (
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

func parseProton(data []byte, limit int) ([]account.Account, error) {
	var f protonFile
	sd, err := decodeStream(data, "protonFile", &f, streamSlice[protonEntry]())
	if err != nil {
		return nil, fmt.Errorf("proton: %w", err)
	}
	out := newAccountList(limit, streamLen(sd, &f.Entries))
	err = streamEach(sd, &f.Entries, func(e *protonEntry) error {
		// Every parameter lives in the uri; entry_type only sanity-checks that
		// an entry marked Steam really carries a Steam secret.
		a, ok, err := parseOTPValue(e.Content.URI, "", e.Content.Name)
		if err != nil {
			return fmt.Errorf("proton entry %s: %w", otpauth.QuoteValue(e.Content.Name), err)
		}
		if !ok {
			return nil
		}
		if strings.EqualFold(e.Content.EntryType, "Steam") && a.Type != account.Steam {
			return fmt.Errorf("proton entry %s: marked Steam but its uri is not a Steam secret", otpauth.QuoteValue(e.Content.Name))
		}
		a.Note = account.CleanNote(e.Note)
		return out.add(a)
	})
	if err != nil {
		return nil, err
	}
	return out.accts, nil
}
