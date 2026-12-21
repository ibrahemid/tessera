package importers

import (
	"encoding/json"
	"fmt"

	"github.com/ibrahemid/tessera/go/internal/account"
	"github.com/ibrahemid/tessera/go/internal/otpauth"
)

type bitwardenFile struct {
	Items       []bitwardenItem `json:"items"`
	Folders     json.RawMessage `json:"folders"`
	Collections json.RawMessage `json:"collections"`
}

type bitwardenItem struct {
	Name  string `json:"name"`
	Notes string `json:"notes"`
	Login *struct {
		Username string `json:"username"`
		TOTP     string `json:"totp"`
	} `json:"login"`
	FolderID      json.RawMessage `json:"folderId"`
	CollectionIDs json.RawMessage `json:"collectionIds"`
	Favorite      json.RawMessage `json:"favorite"`
}

// parseBitwardenItems walks the item list shared by the Bitwarden password
// manager and Bitwarden Authenticator exports. Items with no login object and
// items whose totp field is empty carry no second factor and are skipped.
func parseBitwardenItems(data []byte, limit int) ([]account.Account, error) {
	var f bitwardenFile
	sd, err := decodeStream(data, "bitwardenFile", &f, streamSlice[bitwardenItem]())
	if err != nil {
		return nil, fmt.Errorf("bitwarden: %w", err)
	}
	table := newGroupTable()
	folders := indexGroups[idGroup](table, f.Folders)
	collections := indexGroups[idGroup](table, f.Collections)
	out := newAccountList(limit, streamLen(sd, &f.Items))
	err = streamEach(sd, &f.Items, func(it *bitwardenItem) error {
		if it.Login == nil {
			return nil
		}
		a, ok, err := parseOTPValue(it.Login.TOTP, it.Name, it.Login.Username)
		if err != nil {
			return fmt.Errorf("bitwarden item %s: %w", otpauth.QuoteValue(it.Name), err)
		}
		if !ok {
			return nil
		}
		a.Note = account.CleanNote(it.Notes)
		table.begin()
		table.pickID(folders, it.FolderID)
		table.pickIDs(collections, it.CollectionIDs)
		a.Folder, a.Tags = table.place()
		a.Pinned = rawIsTrue(it.Favorite)
		return out.add(a)
	})
	if err != nil {
		return nil, err
	}
	return out.accts, nil
}
