package importers

import (
	"bytes"
	"encoding/csv"
	"io"
)

// csvReader is encoding/csv's Reader with its default settings and a variable
// number of fields, reading an in-memory buffer. A record keeps only its first
// width fields, so a row's memory is bounded by its kept fields; records,
// positions and errors are encoding/csv's.
type csvReader struct {
	data    []byte
	off     int
	numLine int
	width   int
	field   []byte
	record  []string
}

func newCSVReader(data []byte, width int) *csvReader {
	return &csvReader{data: data, width: width, record: make([]string, 0, width)}
}

// readLine returns the next line without its line ending and whether it ended
// in "\n", after encoding/csv turns "\r\n" into "\n" and drops a "\r" before
// the end of the input. ok is false when nothing was left to read.
func (r *csvReader) readLine() (line []byte, nl, ok bool) {
	r.numLine++
	if r.off >= len(r.data) {
		return nil, false, false
	}
	rest := r.data[r.off:]
	if i := bytes.IndexByte(rest, '\n'); i >= 0 {
		line, nl = rest[:i], true
		r.off += i + 1
	} else {
		line = rest
		r.off = len(r.data)
	}
	return bytes.TrimSuffix(line, []byte("\r")), nl, true
}

// read returns the next record's first width fields and its number of fields,
// or io.EOF at the end of the input. The fields are valid until the next call.
func (r *csvReader) read() ([]string, int, error) {
	var line []byte
	var nl, ok bool
	for {
		if line, nl, ok = r.readLine(); !ok {
			return nil, 0, io.EOF
		}
		if len(line) > 0 {
			break
		}
	}
	recLine := r.numLine
	posLine, posCol := r.numLine, 1
	r.record = r.record[:0]
	n := 0
	keep := func(field []byte) {
		if n < r.width {
			r.record = append(r.record, string(field))
		}
		n++
	}
	for {
		if len(line) == 0 || line[0] != '"' {
			i := bytes.IndexByte(line, ',')
			field := line
			if i >= 0 {
				field = line[:i]
			}
			if j := bytes.IndexByte(field, '"'); j >= 0 {
				return nil, 0, &csv.ParseError{StartLine: recLine, Line: r.numLine, Column: posCol + j, Err: csv.ErrBareQuote}
			}
			keep(field)
			if i < 0 {
				return r.record, n, nil
			}
			line = line[i+1:]
			posCol += i + 1
			continue
		}
		line = line[1:]
		posCol++
		kept := n < r.width
		r.field = r.field[:0]
		for {
			if i := bytes.IndexByte(line, '"'); i >= 0 {
				if kept {
					r.field = append(r.field, line[:i]...)
				}
				line = line[i+1:]
				posCol += i + 1
				switch {
				case len(line) > 0 && line[0] == '"':
					if kept {
						r.field = append(r.field, '"')
					}
					line = line[1:]
					posCol++
					continue
				case len(line) > 0 && line[0] == ',':
					line = line[1:]
					posCol++
					keep(r.field)
				case len(line) == 0:
					keep(r.field)
					return r.record, n, nil
				default:
					return nil, 0, &csv.ParseError{StartLine: recLine, Line: r.numLine, Column: posCol - 1, Err: csv.ErrQuote}
				}
				break
			}
			if len(line) == 0 && !nl {
				return nil, 0, &csv.ParseError{StartLine: recLine, Line: posLine, Column: posCol, Err: csv.ErrQuote}
			}
			if kept {
				r.field = append(r.field, line...)
				if nl {
					r.field = append(r.field, '\n')
				}
			}
			posCol += len(line)
			if nl {
				posCol++
			}
			line, nl, _ = r.readLine()
			if len(line) > 0 || nl {
				posLine++
				posCol = 1
			}
		}
	}
}
