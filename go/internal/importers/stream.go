package importers

import (
	"bytes"
	"encoding/json"
	"encoding/json/jsontext"
	jsonv2 "encoding/json/v2"
	"errors"
	"iter"
	"sync"
)

// arrayRun is one occurrence of a streamed array: the offset of its next
// element and how many elements remain.
type arrayRun struct {
	start int
	n     int
}

// streamDecoder checks an export's large arrays in full but holds them one
// element at a time: element j of every recorded occurrence decodes into one
// value, which is element j of the slice that decoding the whole document builds.
type streamDecoder struct {
	data     []byte
	base     int
	rootName string
	opts     jsonv2.Options
	nested   int
	checked  bool
	runs     map[any][]arrayRun
	elem     *elemDecoder
}

// elemDecoder decodes streamed elements in place. It is pooled because
// encoding/json/v2 gives each decoder its own string cache.
type elemDecoder struct {
	dec *jsontext.Decoder
	in  bytes.Buffer
}

var elemDecoders = sync.Pool{New: func() any {
	e := &elemDecoder{}
	e.dec = jsontext.NewDecoder(&e.in)
	return e
}}

// releaseElem returns the element decoder to the pool, holding no input.
func (sd *streamDecoder) releaseElem() {
	sd.elem.in = bytes.Buffer{}
	sd.elem.dec.Reset(&sd.elem.in)
	elemDecoders.Put(sd.elem)
	sd.elem = nil
}

type streamHook func(*streamDecoder) *jsonv2.Unmarshalers

var errStopStream = errors.New("importers: stop streaming")

// streamSlice hooks every []T in a streamed decode.
func streamSlice[T any]() streamHook {
	return func(sd *streamDecoder) *jsonv2.Unmarshalers {
		var spare *T
		return jsonv2.UnmarshalFromFunc(func(dec *jsontext.Decoder, p *[]T) error {
			switch dec.PeekKind() {
			case '[':
			case 'n':
				if sd.nested == 0 {
					delete(sd.runs, p)
				}
				return errors.ErrUnsupported
			default:
				return errors.ErrUnsupported
			}
			if _, err := dec.ReadToken(); err != nil {
				return err
			}
			start := sd.base + int(dec.InputOffset())
			elem := spare
			spare = nil
			if elem == nil {
				elem = new(T)
			}
			sd.nested++
			n, err := streamElements(sd, dec, elem)
			sd.nested--
			spare = elem
			if err != nil {
				return err
			}
			if _, err := dec.ReadToken(); err != nil {
				return err
			}
			if sd.nested > 0 {
				return nil
			}
			if n == 0 {
				delete(sd.runs, p)
				return nil
			}
			sd.runs[p] = append(sd.runs[p], arrayRun{start: start, n: n})
			return nil
		})
	}
}

func streamElements[T any](sd *streamDecoder, dec *jsontext.Decoder, elem *T) (int, error) {
	n := 0
	for dec.PeekKind() != ']' {
		if sd.checked {
			if err := dec.SkipValue(); err != nil {
				return n, err
			}
		} else {
			*elem = *new(T)
			if err := jsonv2.UnmarshalDecode(dec, elem); err != nil {
				// Decoding the whole document names the root type in type errors.
				if ute, ok := errors.AsType[*json.UnmarshalTypeError](err); ok {
					ute.Struct = sd.rootName
				}
				return n, err
			}
		}
		n++
	}
	return n, nil
}

// decodeStream runs the checking pass of a streamed decode of data into v.
// rootName is the name of v's type, which encoding/json puts in type errors.
func decodeStream(data []byte, rootName string, v any, hooks ...streamHook) (*streamDecoder, error) {
	sd := &streamDecoder{data: data, rootName: rootName, runs: map[any][]arrayRun{}}
	us := make([]*jsonv2.Unmarshalers, len(hooks))
	for i, h := range hooks {
		us[i] = h(sd)
	}
	sd.opts = jsonv2.JoinOptions(json.DefaultOptionsV1(), jsonv2.WithUnmarshalers(jsonv2.JoinUnmarshalers(us...)))
	if err := jsonv2.Unmarshal(data, v, sd.opts); err != nil {
		return nil, err
	}
	sd.checked = true
	return sd, nil
}

// streamLen is how many elements streamEach visits for the streamed slice *p.
func streamLen[T any](sd *streamDecoder, p *[]T) int {
	runs := sd.runs[p]
	if len(runs) == 0 {
		return 0
	}
	return runs[len(runs)-1].n
}

// streamEach calls fn with each element of the streamed slice *p in order.
// fn may return errStopStream to end the walk early without an error.
func streamEach[T any](sd *streamDecoder, p *[]T, fn func(*T) error) error {
	runs := sd.runs[p]
	delete(sd.runs, p)
	if len(runs) == 0 {
		return nil
	}
	parent := sd.runs
	defer func() { sd.runs = parent }()
	child := map[any][]arrayRun{}
	if sd.elem == nil {
		sd.elem = elemDecoders.Get().(*elemDecoder)
		defer sd.releaseElem()
	}
	n := runs[len(runs)-1].n
	var elem T
	for range n {
		clear(child)
		sd.runs = child
		elem = *new(T)
		live := runs[:0]
		for _, r := range runs {
			s := skipSpace(sd.data, r.start)
			e := skipValue(sd.data, s)
			sd.base = s
			sd.elem.in = *bytes.NewBuffer(sd.data[s:e])
			sd.elem.dec.Reset(&sd.elem.in, sd.opts)
			if err := jsonv2.UnmarshalDecode(sd.elem.dec, &elem); err != nil {
				return err
			}
			if r.n > 1 {
				live = append(live, arrayRun{start: skipSpace(sd.data, e) + 1, n: r.n - 1})
			}
		}
		runs = live
		if err := fn(&elem); err != nil {
			if err == errStopStream {
				return nil
			}
			return err
		}
	}
	return nil
}

// The scanners below only walk JSON that already parsed.

func skipSpace(b []byte, i int) int {
	for i < len(b) {
		switch b[i] {
		case ' ', '\t', '\n', '\r':
			i++
		default:
			return i
		}
	}
	return i
}

func skipString(b []byte, i int) int {
	for i++; i < len(b); i++ {
		switch b[i] {
		case '\\':
			i++
		case '"':
			return i + 1
		}
	}
	return len(b)
}

func skipValue(b []byte, i int) int {
	if i >= len(b) {
		return i
	}
	switch b[i] {
	case '"':
		return skipString(b, i)
	case '{', '[':
		depth := 0
		for i < len(b) {
			switch b[i] {
			case '"':
				i = skipString(b, i)
				continue
			case '{', '[':
				depth++
			case '}', ']':
				depth--
				if depth == 0 {
					return i + 1
				}
			}
			i++
		}
		return len(b)
	}
	for i < len(b) {
		switch b[i] {
		case ',', ']', '}', ' ', '\t', '\n', '\r':
			return i
		}
		i++
	}
	return i
}

// rawElems yields the elements of raw when it holds a JSON array.
func rawElems(raw []byte) iter.Seq[[]byte] {
	return func(yield func([]byte) bool) {
		i := skipSpace(raw, 0)
		if i >= len(raw) || raw[i] != '[' {
			return
		}
		for i = skipSpace(raw, i+1); i < len(raw) && raw[i] != ']'; {
			e := skipValue(raw, i)
			if !yield(raw[i:e]) {
				return
			}
			i = skipSpace(raw, e)
			if i < len(raw) && raw[i] == ',' {
				i = skipSpace(raw, i+1)
			}
		}
	}
}

// rawMembers yields the names, decoded as encoding/json decodes map keys, and
// the values of raw's members when it holds a JSON object.
func rawMembers(raw []byte) iter.Seq2[string, []byte] {
	return func(yield func(string, []byte) bool) {
		i := skipSpace(raw, 0)
		if i >= len(raw) || raw[i] != '{' {
			return
		}
		for i = skipSpace(raw, i+1); i < len(raw) && raw[i] == '"'; {
			e := skipString(raw, i)
			name := memberName(raw[i:e])
			v := skipSpace(raw, skipSpace(raw, e)+1)
			ve := skipValue(raw, v)
			if !yield(name, raw[v:ve]) {
				return
			}
			i = skipSpace(raw, ve)
			if i < len(raw) && raw[i] == ',' {
				i = skipSpace(raw, i+1)
			}
		}
	}
}

func memberName(quoted []byte) string {
	for _, c := range quoted {
		if c == '\\' || c >= 0x80 {
			var s string
			if json.Unmarshal(quoted, &s) != nil {
				return ""
			}
			return s
		}
	}
	return string(quoted[1 : len(quoted)-1])
}

func hasMember(raw []byte, name string) bool {
	for n := range rawMembers(raw) {
		if n == name {
			return true
		}
	}
	return false
}

// objectArray reports whether raw holds a JSON array whose elements are all
// objects or null, which is what decoding it into a slice of maps accepts, and
// returns its first element.
func objectArray(raw []byte) (first []byte, ok bool) {
	i := skipSpace(raw, 0)
	if i >= len(raw) || raw[i] != '[' {
		return nil, false
	}
	for e := range rawElems(raw) {
		if e[0] != '{' && e[0] != 'n' {
			return nil, false
		}
		if first == nil {
			first = e
		}
	}
	return first, true
}
