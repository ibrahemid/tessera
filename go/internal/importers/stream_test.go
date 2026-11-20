package importers

import (
	"encoding/json"
	"reflect"
	"testing"
)

type streamTestItem struct {
	Name string            `json:"name"`
	Tags []string          `json:"tags"`
	Meta map[string]string `json:"meta"`
}

type streamTestFile struct {
	Items []streamTestItem `json:"items"`
	Kind  string           `json:"kind"`
}

// streamTestCollect decodes data with the streamed slices and rebuilds what
// decoding the whole document gives.
func streamTestCollect(data []byte) (streamTestFile, error) {
	var f streamTestFile
	sd, err := decodeStream(data, "streamTestFile", &f, streamSlice[streamTestItem](), streamSlice[string]())
	if err != nil {
		return streamTestFile{}, err
	}
	var items []streamTestItem
	err = streamEach(sd, &f.Items, func(it *streamTestItem) error {
		got := streamTestItem{Name: it.Name, Meta: it.Meta}
		err := streamEach(sd, &it.Tags, func(tag *string) error {
			got.Tags = append(got.Tags, *tag)
			return nil
		})
		items = append(items, got)
		return err
	})
	f.Items = items
	return f, err
}

func normalizeStreamTestFile(f streamTestFile) streamTestFile {
	if len(f.Items) == 0 {
		f.Items = nil
	}
	for i := range f.Items {
		if len(f.Items[i].Tags) == 0 {
			f.Items[i].Tags = nil
		}
	}
	return f
}

func TestStreamedDecodeMatchesWholeDecode(t *testing.T) {
	docs := []string{
		`{"items":[{"name":"a","tags":["x","y"]},{"name":"b"}],"kind":"k"}`,
		`{"items":[{"name":"a","tags":["x"]}],"items":[{"tags":["y","z"]},{"name":"b"}]}`,
		`{"items":[{"name":"a"},{"name":"b"}],"items":[{"tags":["t"]}]}`,
		`{"items":[{"name":"a"}],"items":null,"items":[{"tags":["t"]}]}`,
		`{"items":[{"name":"a"}],"items":[],"items":[{"tags":["t"]}]}`,
		`{"items":[{"name":"a","tags":["x","y"],"tags":["z"]}]}`,
		`{"items":[{"name":"a","tags":["x"],"tags":null}]}`,
		`{"items":[{"name":"a","meta":{"k":"1"}}],"items":[{"meta":{"j":"2"}}]}`,
		`{"items":[null,{"name":"b"}],"items":[{"name":"a"},null]}`,
		`{"ITEMS":[{"NAME":"a"}],"\u0069tems":[{"\u006eame":"b"}]}`,
		`{"items":[{"name":"a","tags":["x"]},{"name":"b","tags":["y"]}],"kind":"k","items":[{"tags":[]}]}`,
		`{"items":[{"name":1}],"kind":"k"}`,
		`{"items":[{"name":"a"},{"tags":[1]}]}`,
		`{"items":[{"tags":"x"}]}`,
		`{"items":[1,{"name":"a"}]}`,
		`{"items":"x"}`,
		`{"items":{}}`,
		`{"items":[{"name":"a"}],"kind":1,"items":[{"name":2}]}`,
		`{"items":[{"name":"a"},]}`,
		`{"items":[{"name":"a"}`,
		`[]`,
		`null`,
	}
	for _, doc := range docs {
		var want streamTestFile
		wantErr := json.Unmarshal([]byte(doc), &want)
		got, gotErr := streamTestCollect([]byte(doc))
		if (wantErr == nil) != (gotErr == nil) || (wantErr != nil && wantErr.Error() != gotErr.Error()) {
			t.Errorf("%s:\nerror %v\nwant  %v", doc, gotErr, wantErr)
			continue
		}
		if wantErr != nil {
			continue
		}
		if !reflect.DeepEqual(normalizeStreamTestFile(got), normalizeStreamTestFile(want)) {
			t.Errorf("%s:\ngot  %+v\nwant %+v", doc, got, want)
		}
	}
}

func TestStreamEachStopsEarlyWithoutAnError(t *testing.T) {
	var f streamTestFile
	sd, err := decodeStream([]byte(`{"items":[{"name":"a"},{"name":"b"},{"name":"c"}]}`), "streamTestFile", &f, streamSlice[streamTestItem]())
	if err != nil {
		t.Fatal(err)
	}
	var seen []string
	err = streamEach(sd, &f.Items, func(it *streamTestItem) error {
		seen = append(seen, it.Name)
		if it.Name == "b" {
			return errStopStream
		}
		return nil
	})
	if err != nil || !reflect.DeepEqual(seen, []string{"a", "b"}) {
		t.Fatalf("seen %v, err %v", seen, err)
	}
}

func TestRawMembersDecodesEscapedNames(t *testing.T) {
	raw := []byte(` {"a":1, "\u0062":[2,{"x":"}"}] ,"c\"d":"e","é":null} `)
	type member struct{ name, value string }
	var got []member
	for name, value := range rawMembers(raw) {
		got = append(got, member{name, string(value)})
	}
	want := []member{{"a", "1"}, {"b", `[2,{"x":"}"}]`}, {`c"d`, `"e"`}, {"é", "null"}}
	if !reflect.DeepEqual(got, want) {
		t.Fatalf("got %q, want %q", got, want)
	}
}

func TestObjectArray(t *testing.T) {
	cases := []struct {
		raw   string
		first string
		ok    bool
	}{
		{`[]`, "", true},
		{` [ null , {"a":[1]} ] `, "null", true},
		{`[{"a":1},{}]`, `{"a":1}`, true},
		{`[{"a":1},2]`, "", false},
		{`["x"]`, "", false},
		{`{}`, "", false},
	}
	for _, tc := range cases {
		first, ok := objectArray([]byte(tc.raw))
		if ok != tc.ok || string(first) != tc.first {
			t.Errorf("%s: first %q ok %v, want %q %v", tc.raw, first, ok, tc.first, tc.ok)
		}
	}
}

func TestParsesReuseTheElementDecoder(t *testing.T) {
	data := []byte(`{"services":[{"secret":"JBSWY3DPEHPK3PXP"}]}`)
	const parses = 2000
	got := allocatedBytes(func() {
		for range parses {
			if _, _, _, err := Parse(data); err != nil {
				t.Fatal(err)
			}
		}
	}) / parses
	if got > maxAllocPerSmallExport {
		t.Fatalf("one parse of a one-entry export allocated %d bytes, over %d", got, maxAllocPerSmallExport)
	}
}
