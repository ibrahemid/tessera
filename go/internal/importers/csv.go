package importers

import (
	"bytes"
	"fmt"
	"io"
	"strings"

	"github.com/ibrahemid/tessera/go/internal/account"
)

// csvFormat describes one registered CSV export: its source name and the
// column indexes the shared OTP-value rule needs.
type csvFormat struct {
	name     string
	titleCol int
	userCol  int
	otpCol   int
	noteCol  int
	pinCol   int
	tagsCol  int
}

// csvHeaders maps an exact header line to its format. Apple publishes no schema
// for its CSV, so the header comes from real exports: if Apple changes it,
// detection stops matching and the file is reported as unrecognized rather than
// parsed against the wrong columns.
var csvHeaders = map[string]csvFormat{
	"Title,URL,Username,Password,Notes,OTPAuth":                        {name: "Apple Passwords", titleCol: 0, userCol: 2, otpCol: 5, noteCol: 4, pinCol: -1, tagsCol: -1},
	"Title,Url,Username,Password,OTPAuth,Favorite,Archived,Tags,Notes": {name: "1Password", titleCol: 0, userCol: 2, otpCol: 4, noteCol: 8, pinCol: 5, tagsCol: 7},
}

// width is the number of leading fields a row's columns read.
func (f csvFormat) width() int {
	return max(f.titleCol, f.userCol, f.otpCol, f.noteCol, f.pinCol, f.tagsCol) + 1
}

var utf8BOM = []byte("\xef\xbb\xbf")

// matchCSVHeader compares the first line of data, byte for byte, against the
// registered export headers.
func matchCSVHeader(data []byte) (csvFormat, bool) {
	line := bytes.TrimPrefix(data, utf8BOM)
	if i := bytes.IndexByte(line, '\n'); i >= 0 {
		line = line[:i]
	}
	line = bytes.TrimSuffix(line, []byte("\r"))
	f, ok := csvHeaders[string(line)]
	return f, ok
}

// MatchCSVHeader reports whether data starts with a registered CSV export
// header. detect calls this so the header table lives in one place.
func MatchCSVHeader(data []byte) bool {
	_, ok := matchCSVHeader(data)
	return ok
}

func parseCSV(data []byte, f csvFormat, limit int) ([]account.Account, error) {
	data = bytes.TrimPrefix(data, utf8BOM)
	r := newCSVReader(data, f.width())
	out := newAccountList(limit, bytes.Count(data, []byte{'\n'}))
	// A malformed record anywhere fails the whole file before any row error.
	var rowErr error
	for i := 0; ; i++ {
		row, n, err := r.read()
		if err == io.EOF {
			break
		}
		if err != nil {
			return nil, fmt.Errorf("%s csv: %w", f.name, err)
		}
		if i == 0 || rowErr != nil {
			continue
		}
		if f.otpCol >= n {
			continue
		}
		title, user := "", ""
		if f.titleCol < n {
			title = row[f.titleCol]
		}
		if f.userCol < n {
			user = row[f.userCol]
		}
		a, ok, err := parseOTPValue(row[f.otpCol], title, user)
		if err != nil {
			rowErr = fmt.Errorf("%s row %d: %w", f.name, i+1, err)
			continue
		}
		if !ok {
			continue
		}
		if f.noteCol < n {
			a.Note = account.CleanNote(row[f.noteCol])
		}
		if f.pinCol >= 0 && f.pinCol < n {
			a.Pinned = strings.EqualFold(strings.TrimSpace(row[f.pinCol]), "true")
		}
		if f.tagsCol >= 0 && f.tagsCol < n {
			a.Tags = cleanTags(strings.SplitSeq(row[f.tagsCol], ";"))
		}
		rowErr = out.add(a)
	}
	if rowErr != nil {
		return nil, rowErr
	}
	return out.accts, nil
}
