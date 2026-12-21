package importers

import (
	"bytes"
	"encoding/csv"
	"errors"
	"io"
	"reflect"
	"strings"
	"testing"
)

var csvReaderSeeds = []string{
	"",
	"\n",
	"\r\n\r\n",
	"a",
	"a\r",
	"a\r\r",
	"a\r\r\n",
	"\r",
	"a,b,c\n1,2,3\n",
	"a,b\n\n\nc\n",
	"a,,\n,\n,,,,,,,,,,,,\n",
	`"a","b""c",d` + "\n",
	`"a` + "\n" + `b"` + "\n",
	`"a` + "\r\n" + `b",c` + "\r\n",
	`"a` + "\n\n" + `b"` + "\n",
	`"abc`,
	`"abc` + "\n",
	`"abc` + "\n\r",
	`"abc` + "\n" + `def`,
	`a"b`,
	`a,b"c`,
	`"a"b`,
	`"a" `,
	`"a",b"`,
	"x\n" + `"a` + "\n" + `b"c`,
	"x\n" + `"a` + "\n" + `b",c"`,
	`""`,
	`"",""` + "\n",
	`"""",""""""` + "\n",
	"\xef\xbb\xbfa,b\n",
	"a,\"\xff\",\xfe\n",
	"Title,URL,Username,Password,Notes,OTPAuth\nt,u,n,p,note,JBSWY3DPEHPK3PXP\n",
}

// readAllCSV reads every record of data with r, keeping the first width fields
// and the field count, up to and including the first error.
func readAllCSV(read func() ([]string, int, error), width int) (records [][]string, counts []int, err error) {
	for {
		rec, n, err := read()
		if err == io.EOF {
			return records, counts, nil
		}
		if err != nil {
			return records, counts, err
		}
		records = append(records, append([]string(nil), rec[:min(n, width)]...))
		counts = append(counts, n)
	}
}

func checkCSVReaderMatchesEncodingCSV(t *testing.T, data string, width int) {
	t.Helper()
	std := csv.NewReader(strings.NewReader(data))
	std.FieldsPerRecord = -1
	wantRecs, wantCounts, wantErr := readAllCSV(func() ([]string, int, error) {
		rec, err := std.Read()
		return rec, len(rec), err
	}, width)
	ours := newCSVReader([]byte(data), width)
	gotRecs, gotCounts, gotErr := readAllCSV(ours.read, width)

	if !reflect.DeepEqual(gotRecs, wantRecs) || !reflect.DeepEqual(gotCounts, wantCounts) {
		t.Fatalf("data %q width %d: records %q counts %v, want %q counts %v", data, width, gotRecs, gotCounts, wantRecs, wantCounts)
	}
	if (gotErr == nil) != (wantErr == nil) {
		t.Fatalf("data %q width %d: error %v, want %v", data, width, gotErr, wantErr)
	}
	if wantErr == nil {
		return
	}
	var got, want *csv.ParseError
	if !errors.As(gotErr, &got) || !errors.As(wantErr, &want) || *got != *want {
		t.Fatalf("data %q width %d: error %#v, want %#v", data, width, gotErr, wantErr)
	}
}

func TestCSVReaderMatchesEncodingCSV(t *testing.T) {
	for _, data := range csvReaderSeeds {
		for _, width := range []int{1, 2, 6, 9} {
			checkCSVReaderMatchesEncodingCSV(t, data, width)
		}
	}
}

func TestCSVReaderKeepsOnlyTheLeadingFields(t *testing.T) {
	r := newCSVReader([]byte(`a,"b",c,"d"`+"\n"), 2)
	rec, n, err := r.read()
	if err != nil || n != 4 || !reflect.DeepEqual(rec, []string{"a", "b"}) {
		t.Fatalf("read = %q, %d, %v; want [a b], 4, nil", rec, n, err)
	}
	if _, _, err := r.read(); err != io.EOF {
		t.Fatalf("second read error = %v, want io.EOF", err)
	}
}

func TestCSVReaderReportsTheRowOfALongRecordsError(t *testing.T) {
	data := "h\n" + strings.Repeat(",", 1000) + `a"` + "\n"
	_, _, err := readAllCSV(newCSVReader([]byte(data), 6).read, 6)
	var pe *csv.ParseError
	if !errors.As(err, &pe) || pe.Line != 2 || pe.Column != 1002 || !errors.Is(err, csv.ErrBareQuote) {
		t.Fatalf("error = %v, want a bare quote on line 2, column 1002", err)
	}
}

func TestCSVFormatWidthCoversEveryColumn(t *testing.T) {
	for header, f := range csvHeaders {
		if got, want := f.width(), len(bytes.Split([]byte(header), []byte(","))); got != want {
			t.Errorf("%s width = %d, want %d", f.name, got, want)
		}
	}
}

func FuzzCSVReaderMatchesEncodingCSV(f *testing.F) {
	for _, data := range csvReaderSeeds {
		f.Add(data, uint8(6))
	}
	f.Fuzz(func(t *testing.T, data string, width uint8) {
		checkCSVReaderMatchesEncodingCSV(t, data, int(width%12)+1)
	})
}
