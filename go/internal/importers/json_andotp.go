package importers

import (
	"encoding/json"
	"fmt"

	"github.com/ibrahemid/tessera/go/internal/account"
	"github.com/ibrahemid/tessera/go/internal/otpauth"
)

type andOTPEntry struct {
	Secret    string          `json:"secret"`
	Issuer    string          `json:"issuer"`
	Label     string          `json:"label"`
	Digits    int             `json:"digits"`
	Type      string          `json:"type"`
	Algorithm string          `json:"algorithm"`
	Period    int             `json:"period"`
	Counter   int64           `json:"counter"`
	Tags      json.RawMessage `json:"tags"`
}

func parseAndOTP(data []byte, limit int) ([]account.Account, error) {
	var entries []andOTPEntry
	sd, err := decodeStream(data, "", &entries, streamSlice[andOTPEntry]())
	if err != nil {
		return nil, fmt.Errorf("andotp: %w", err)
	}
	out := newAccountList(limit, streamLen(sd, &entries))
	err = streamEach(sd, &entries, func(e *andOTPEntry) error {
		a, err := buildAccount(e.Type, e.Issuer, e.Label, e.Secret,
			e.Algorithm, e.Digits, e.Period, e.Counter)
		if err != nil {
			return fmt.Errorf("andotp entry %s: %w", otpauth.QuoteValue(e.Issuer), err)
		}
		a.Tags = cleanTags(rawStrings(e.Tags))
		return out.add(a)
	})
	if err != nil {
		return nil, err
	}
	return out.accts, nil
}
