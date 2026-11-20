package otpauth

import (
	"errors"
	"strings"
	"testing"

	"github.com/ibrahemid/tessera/go/internal/account"
	"github.com/ibrahemid/tessera/go/internal/spectest"
)

func mustFormat(t *testing.T, a account.Account) string {
	t.Helper()
	uri, err := Format(a)
	if err != nil {
		t.Fatalf("Format(%q): %v", a.ID, err)
	}
	return uri
}

func TestFormatRefusesAnUnknownType(t *testing.T) {
	for _, typ := range []account.Type{"future-otp", "", "TOTP", "push"} {
		a := account.Account{ID: "u-1", Type: typ, Issuer: "Okta", Account: "you@example.com",
			Secret: []byte("12345678901234567890"), Algorithm: "SHA1", Digits: 6, Period: 30}
		uri, err := Format(a)
		var unknown *UnknownTypeError
		if !errors.As(err, &unknown) || uri != "" {
			t.Fatalf("Format of type %q = %q, %v; want no URI and an *UnknownTypeError", typ, uri, err)
		}
		if unknown.ID != "u-1" || unknown.Type != typ {
			t.Fatalf("error carries %q/%q, want u-1/%q", unknown.ID, unknown.Type, typ)
		}
		if err := CheckType(a); !errors.As(err, &unknown) {
			t.Fatalf("CheckType of type %q = %v, want an *UnknownTypeError", typ, err)
		}
	}
}

func TestFormatWritesEveryKnownType(t *testing.T) {
	for _, typ := range []account.Type{account.TOTP, account.HOTP, account.Steam} {
		a := account.Account{ID: "k", Type: typ, Issuer: "Acme", Account: "me",
			Secret: []byte("12345678901234567890"), Algorithm: "SHA1", Digits: 6, Period: 30}
		if err := CheckType(a); err != nil {
			t.Fatalf("CheckType(%s): %v", typ, err)
		}
		if uri := mustFormat(t, a); !strings.HasPrefix(uri, "otpauth://"+string(typ)+"/") {
			t.Fatalf("Format(%s) = %q", typ, uri)
		}
	}
}

func TestUnknownTypeErrorText(t *testing.T) {
	err := &UnknownTypeError{ID: "a\"b", Type: "future\notp"}
	if got, want := err.Error(), `account "a\"b": unknown type "future\notp"; update Tessera to export it`; got != want {
		t.Fatalf("Error() = %q, want %q", got, want)
	}
	if got, want := err.Reason(), `unknown type "future\notp"; update Tessera to export it`; got != want {
		t.Fatalf("Reason() = %q, want %q", got, want)
	}
}

func TestUnknownTypeVectorsGetNoURI(t *testing.T) {
	var v struct {
		UnknownType struct {
			Payload  string `json:"payload"`
			Accounts []struct {
				ID          string `json:"id"`
				LinkError   string `json:"link_error"`
				LinkMessage string `json:"link_message"`
			} `json:"accounts"`
		} `json:"unknown_type"`
	}
	spectest.Load(t, &v)
	accts, err := account.ParseCanonicalJSON([]byte(v.UnknownType.Payload))
	if err != nil {
		t.Fatalf("parse unknown_type payload: %v", err)
	}
	if len(accts) == 0 || len(accts) != len(v.UnknownType.Accounts) {
		t.Fatalf("%d accounts, %d cases", len(accts), len(v.UnknownType.Accounts))
	}
	for i, a := range accts {
		want := v.UnknownType.Accounts[i]
		uri, err := Format(a)
		var unknown *UnknownTypeError
		if want.LinkError != "unknown_type" || !errors.As(err, &unknown) || uri != "" {
			t.Fatalf("account %q: Format = %q, %v; vector link_error %q", a.ID, uri, err, want.LinkError)
		}
		if err.Error() != want.LinkMessage {
			t.Fatalf("account %q: error %q, want %q", a.ID, err.Error(), want.LinkMessage)
		}
	}
}
