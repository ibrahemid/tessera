package importers

import (
	"encoding/json"
	"fmt"
	"slices"

	"github.com/ibrahemid/tessera/go/internal/account"
	"github.com/ibrahemid/tessera/go/internal/otpauth"
)

type onePUXFile struct {
	Accounts []onePUXAccount `json:"accounts"`
}

// Aliases keep type errors naming the unnamed struct types nested literals give.
type onePUXAccount = struct {
	Vaults []onePUXVault `json:"vaults"`
}

type onePUXVault = struct {
	Attrs json.RawMessage `json:"attrs"`
	Items []onePUXItem    `json:"items"`
}

type onePUXLoginField = struct {
	Value       string `json:"value"`
	Designation string `json:"designation"`
}

type onePUXSection = struct {
	Fields []onePUXField `json:"fields"`
}

type onePUXField = struct {
	Value json.RawMessage `json:"value"`
}

type onePUXItem struct {
	Details struct {
		NotesPlain  string             `json:"notesPlain"`
		LoginFields []onePUXLoginField `json:"loginFields"`
		Sections    []onePUXSection    `json:"sections"`
	} `json:"details"`
	Overview struct {
		Title string          `json:"title"`
		Tags  json.RawMessage `json:"tags"`
	} `json:"overview"`
	FavIndex json.RawMessage `json:"favIndex"`
}

type onePUXVaultAttrs struct {
	Name json.RawMessage `json:"name"`
}

// parse1PUXData reads the export.data document at the heart of a 1Password
// 1PUX archive.
func parse1PUXData(data []byte, limit int) ([]account.Account, error) {
	var f onePUXFile
	sd, err := decodeStream(data, "onePUXFile", &f,
		streamSlice[onePUXAccount](), streamSlice[onePUXVault](), streamSlice[onePUXItem](),
		streamSlice[onePUXLoginField](), streamSlice[onePUXSection](), streamSlice[onePUXField]())
	if err != nil {
		return nil, fmt.Errorf("1password: %w", err)
	}
	out := newAccountList(limit, 0)
	err = streamEach(sd, &f.Accounts, func(acct *onePUXAccount) error {
		return streamEach(sd, &acct.Vaults, func(vault *onePUXVault) error {
			var attrs onePUXVaultAttrs
			rawObject(vault.Attrs, &attrs)
			vaultName, _ := rawString(attrs.Name)
			folder := account.CleanText(vaultName)
			return streamEach(sd, &vault.Items, func(item *onePUXItem) error {
				username := ""
				err := streamEach(sd, &item.Details.LoginFields, func(lf *onePUXLoginField) error {
					if lf.Designation == "username" {
						username = lf.Value
						return errStopStream
					}
					return nil
				})
				if err != nil {
					return err
				}
				fallback := otpFallback{issuer: item.Overview.Title, account: username}
				var note string
				var tags []string
				var pinned, read bool
				return streamEach(sd, &item.Details.Sections, func(section *onePUXSection) error {
					return streamEach(sd, &section.Fields, func(field *onePUXField) error {
						var v struct {
							TOTP string `json:"totp"`
						}
						if len(field.Value) == 0 || json.Unmarshal(field.Value, &v) != nil {
							return nil
						}
						a, ok, err := parseItemOTPValue(v.TOTP, &fallback)
						if err != nil {
							return fmt.Errorf("1password item %s: %w", otpauth.QuoteValue(item.Overview.Title), err)
						}
						if !ok {
							return nil
						}
						if !read {
							note = account.CleanNote(item.Details.NotesPlain)
							tags = slices.Clip(cleanTags(rawStrings(item.Overview.Tags)))
							pinned = rawIsPositive(item.FavIndex)
							read = true
						}
						a.Note = note
						a.Folder = folder
						a.Tags = tags
						a.Pinned = pinned
						return out.add(a)
					})
				})
			})
		})
	})
	if err != nil {
		return nil, err
	}
	return out.accts, nil
}
