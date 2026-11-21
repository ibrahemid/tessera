package importers

import (
	"encoding/json"
	"fmt"

	"github.com/ibrahemid/tessera/go/internal/account"
	"github.com/ibrahemid/tessera/go/internal/otpauth"
)

type twofasFile struct {
	Services []twofasService `json:"services"`
	Groups   json.RawMessage `json:"groups"`
}

type twofasService struct {
	Name   string `json:"name"`
	Secret string `json:"secret"`
	OTP    struct {
		Account   string `json:"account"`
		Issuer    string `json:"issuer"`
		Digits    int    `json:"digits"`
		Period    int    `json:"period"`
		Algorithm string `json:"algorithm"`
		TokenType string `json:"tokenType"`
		Counter   int64  `json:"counter"`
	} `json:"otp"`
	GroupID json.RawMessage `json:"groupId"`
}

func parse2FAS(data []byte, limit int) ([]account.Account, error) {
	var f twofasFile
	sd, err := decodeStream(data, "twofasFile", &f, streamSlice[twofasService]())
	if err != nil {
		return nil, fmt.Errorf("2fas: %w", err)
	}
	table := newGroupTable()
	groups := indexGroups[idGroup](table, f.Groups)
	out := newAccountList(limit, streamLen(sd, &f.Services))
	err = streamEach(sd, &f.Services, func(s *twofasService) error {
		issuer := s.OTP.Issuer
		if issuer == "" {
			issuer = s.Name
		}
		a, err := buildAccount(s.OTP.TokenType, issuer, s.OTP.Account, s.Secret,
			s.OTP.Algorithm, s.OTP.Digits, s.OTP.Period, s.OTP.Counter)
		if err != nil {
			return fmt.Errorf("2fas service %s: %w", otpauth.QuoteValue(s.Name), err)
		}
		table.begin()
		table.pickID(groups, s.GroupID)
		a.Folder, a.Tags = table.place()
		return out.add(a)
	})
	if err != nil {
		return nil, err
	}
	return out.accts, nil
}
