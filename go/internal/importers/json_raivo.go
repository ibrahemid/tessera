package importers

import (
	"encoding/json"
	"fmt"

	"github.com/ibrahemid/tessera/go/internal/account"
	"github.com/ibrahemid/tessera/go/internal/otpauth"
)

type raivoEntry struct {
	Issuer    string          `json:"issuer"`
	Account   string          `json:"account"`
	Secret    string          `json:"secret"`
	Algorithm string          `json:"algorithm"`
	Digits    string          `json:"digits"`
	Kind      string          `json:"kind"`
	Timer     string          `json:"timer"`
	Counter   string          `json:"counter"`
	Pinned    json.RawMessage `json:"pinned"`
}

func parseRaivo(data []byte, limit int) ([]account.Account, error) {
	var entries []raivoEntry
	sd, err := decodeStream(data, "", &entries, streamSlice[raivoEntry]())
	if err != nil {
		return nil, err
	}
	out := newAccountList(limit, streamLen(sd, &entries))
	err = streamEach(sd, &entries, func(e *raivoEntry) error {
		// Raivo stores numbers as strings.
		if e.Secret == "" {
			return fmt.Errorf("raivo entry %s: missing secret", otpauth.QuoteValue(e.Issuer))
		}
		digits, err := atoiDefault(e.Digits, 6)
		if err != nil {
			return fmt.Errorf("raivo entry %s: digits: %w", otpauth.QuoteValue(e.Issuer), err)
		}
		period, err := atoiDefault(e.Timer, 30)
		if err != nil {
			return fmt.Errorf("raivo entry %s: timer: %w", otpauth.QuoteValue(e.Issuer), err)
		}
		counter, err := atoiDefault(e.Counter, 0)
		if err != nil {
			return fmt.Errorf("raivo entry %s: counter: %w", otpauth.QuoteValue(e.Issuer), err)
		}
		a, err := buildAccount(e.Kind, e.Issuer, e.Account, e.Secret,
			e.Algorithm, digits, period, int64(counter))
		if err != nil {
			return fmt.Errorf("raivo entry %s: %w", otpauth.QuoteValue(e.Issuer), err)
		}
		pinned, _ := rawString(e.Pinned)
		a.Pinned = pinned == "true" || rawIsTrue(e.Pinned)
		return out.add(a)
	})
	if err != nil {
		return nil, err
	}
	return out.accts, nil
}
