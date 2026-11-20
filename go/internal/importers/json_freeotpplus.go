package importers

import (
	"errors"
	"fmt"
	"strings"

	"github.com/ibrahemid/tessera/go/internal/account"
	"github.com/ibrahemid/tessera/go/internal/otpauth"
)

type freeOTPPlusFile struct {
	Tokens     []freeOTPPlusToken `json:"tokens"`
	TokenOrder []string           `json:"tokenOrder"`
}

type freeOTPPlusToken struct {
	IssuerInt string `json:"issuerInt"`
	IssuerExt string `json:"issuerExt"`
	IssuerAlt string `json:"issuerAlt"`
	Label     string `json:"label"`
	LabelAlt  string `json:"labelAlt"`
	Type      string `json:"type"`
	Algo      string `json:"algo"`
	Secret    []int  `json:"secret"`
	Digits    int    `json:"digits"`
	Counter   int64  `json:"counter"`
	Period    int    `json:"period"`
}

func parseFreeOTPPlus(data []byte, limit int) ([]account.Account, error) {
	var f freeOTPPlusFile
	sd, err := decodeStream(data, "freeOTPPlusFile", &f,
		streamSlice[freeOTPPlusToken](), streamSlice[string](), streamSlice[int]())
	if err != nil {
		return nil, fmt.Errorf("freeotp+: %w", err)
	}
	out := newAccountList(limit, streamLen(sd, &f.Tokens))
	err = streamEach(sd, &f.Tokens, func(tk *freeOTPPlusToken) error {
		issuer := tk.IssuerExt
		if issuer == "" {
			issuer = tk.IssuerInt
		}
		if tk.IssuerAlt != "" {
			issuer = tk.IssuerAlt
		}
		label := tk.Label
		if tk.LabelAlt != "" {
			label = tk.LabelAlt
		}
		typ := tk.Type
		// FreeOTP+ has no Steam token type: a Steam account is stored as a
		// TOTP token whose issuer is "Steam" and whose codes come out of a
		// different alphabet.
		if strings.EqualFold(issuer, "Steam") && strings.EqualFold(typ, "TOTP") {
			typ = "steam"
		}
		secret, err := javaSignedBytes(sd, &tk.Secret)
		if err != nil {
			return fmt.Errorf("freeotp+ token %s: %w", otpauth.QuoteValue(issuer), err)
		}
		counter := tk.Counter
		if strings.EqualFold(tk.Type, "HOTP") {
			// FreeOTP+ persists counter-1 and adds one back when it rebuilds
			// the URI, so the stored value is one step behind the real counter.
			counter++
		}
		a, err := buildAccountRaw(typ, issuer, label, secret,
			tk.Algo, tk.Digits, tk.Period, counter)
		if err != nil {
			return fmt.Errorf("freeotp+ token %s: %w", otpauth.QuoteValue(issuer), err)
		}
		return out.add(a)
	})
	if err != nil {
		return nil, err
	}
	return out.accts, nil
}

var errSecretByteRange = errors.New("secret byte out of range")

// javaSignedBytes converts Gson's byte[] rendering — a JSON array of Java
// signed bytes, -128..127 — into raw key bytes.
func javaSignedBytes(sd *streamDecoder, vals *[]int) ([]byte, error) {
	var out []byte
	err := streamEach(sd, vals, func(v *int) error {
		if *v < -128 || *v > 255 {
			return errSecretByteRange
		}
		out = append(out, byte(*v))
		return nil
	})
	if err != nil {
		return nil, err
	}
	if len(out) == 0 {
		return nil, errors.New("missing secret")
	}
	return out, nil
}
