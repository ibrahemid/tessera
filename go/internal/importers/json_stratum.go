package importers

import (
	"encoding/json"
	"fmt"

	"github.com/ibrahemid/tessera/go/internal/account"
	"github.com/ibrahemid/tessera/go/internal/otpauth"
)

type stratumFile struct {
	Authenticators          []stratumEntry  `json:"Authenticators"`
	Categories              json.RawMessage `json:"Categories"`
	AuthenticatorCategories json.RawMessage `json:"AuthenticatorCategories"`
}

type stratumMembership struct {
	CategoryID          json.RawMessage `json:"CategoryId"`
	AuthenticatorSecret json.RawMessage `json:"AuthenticatorSecret"`
}

type stratumEntry struct {
	Type      int    `json:"Type"`
	Issuer    string `json:"Issuer"`
	Username  string `json:"Username"`
	Secret    string `json:"Secret"`
	Algorithm int    `json:"Algorithm"`
	Digits    int    `json:"Digits"`
	Period    int    `json:"Period"`
	Counter   int64  `json:"Counter"`
}

func parseStratum(data []byte, limit int) ([]account.Account, error) {
	var f stratumFile
	sd, err := decodeStream(data, "stratumFile", &f, streamSlice[stratumEntry]())
	if err != nil {
		return nil, fmt.Errorf("stratum: %w", err)
	}
	table := newGroupTable()
	categories := indexGroups[idGroup](table, f.Categories)
	memberships := map[string][]json.RawMessage{}
	var m stratumMembership
	for raw := range rawElems(f.AuthenticatorCategories) {
		m = stratumMembership{}
		if !rawObject(raw, &m) {
			continue
		}
		if secret, ok := rawString(m.AuthenticatorSecret); ok {
			memberships[secret] = append(memberships[secret], m.CategoryID)
		}
	}
	placed := map[string]struct {
		folder string
		tags   []string
	}{}
	out := newAccountList(limit, streamLen(sd, &f.Authenticators))
	err = streamEach(sd, &f.Authenticators, func(e *stratumEntry) error {
		typ, err := stratumType(e.Type)
		if err != nil {
			return fmt.Errorf("stratum entry %s: %w", otpauth.QuoteValue(e.Issuer), err)
		}
		algo, err := stratumAlgorithm(e.Algorithm)
		if err != nil {
			return fmt.Errorf("stratum entry %s: %w", otpauth.QuoteValue(e.Issuer), err)
		}
		a, err := buildAccount(typ, e.Issuer, e.Username, e.Secret,
			algo, e.Digits, e.Period, e.Counter)
		if err != nil {
			return fmt.Errorf("stratum entry %s: %w", otpauth.QuoteValue(e.Issuer), err)
		}
		if ids, ok := memberships[e.Secret]; ok {
			p, done := placed[e.Secret]
			if !done {
				table.begin()
				for _, id := range ids {
					table.pickID(categories, id)
				}
				p.folder, p.tags = table.place()
				placed[e.Secret] = p
			}
			a.Folder, a.Tags = p.folder, p.tags
		}
		return out.add(a)
	})
	if err != nil {
		return nil, err
	}
	return out.accts, nil
}

func stratumType(t int) (string, error) {
	switch t {
	case 1:
		return "hotp", nil
	case 2:
		return "totp", nil
	case 3:
		return "", fmt.Errorf("unsupported account type mOTP")
	case 4:
		return "steam", nil
	case 5:
		return "", fmt.Errorf("unsupported account type Yandex OTP")
	default:
		return "", fmt.Errorf("unsupported account type %d", t)
	}
}

func stratumAlgorithm(a int) (string, error) {
	switch a {
	case 0:
		return "SHA1", nil
	case 1:
		return "SHA256", nil
	case 2:
		return "SHA512", nil
	default:
		return "", fmt.Errorf("unsupported algorithm %d", a)
	}
}
