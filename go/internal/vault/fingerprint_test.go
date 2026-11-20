package vault

import (
	"bytes"
	"crypto/sha256"
	"encoding/base64"
	"encoding/hex"
	"errors"
	"slices"
	"strings"
	"testing"
)

const vectorWrap = `{"type":"passphrase","kdf":"argon2id","params":{"v":1,"m":131072,"t":3,"p":4},"salt":"AAECAwQFBgcICQoLDA0ODw==","nonce":"EBESExQVFhcYGRobHB0eHyAhIiMkJSYn","ct":"KCkqKywtLi8wMTIzNDU2Nzg5Ojs8PT4/QEFCQ0RFRkdISUpLTE1OT1BRUlNUVVZX"}`

func envelopeWithWraps(t *testing.T, wraps ...string) *Envelope {
	t.Helper()
	b64 := func(b byte, n int) string { return base64.StdEncoding.EncodeToString(bytes.Repeat([]byte{b}, n)) }
	doc := `{"version":1,"aead":"xchacha20poly1305","wraps":[` + strings.Join(wraps, ",") +
		`],"payload":{"nonce":"` + b64(7, nonceLen) + `","ct":"` + b64(8, 32) + `"}}`
	e, err := Unmarshal([]byte(doc))
	if err != nil {
		t.Fatalf("unmarshal %s: %v", doc, err)
	}
	return e
}

func soleFingerprint(t *testing.T, wrapJSON string) string {
	t.Helper()
	fps := envelopeWithWraps(t, wrapJSON).PassphraseWrapFingerprints()
	if len(fps) != 1 {
		t.Fatalf("%s: fingerprints = %v, want one", wrapJSON, fps)
	}
	return fps[0]
}

func TestWrapFingerprintMatchesSpecVector(t *testing.T) {
	if got := soleFingerprint(t, vectorWrap); got != "10b3ffab89b8d7526d0e7b0aeb5d49690a8270e71e3d4090373e61362af411c9" {
		t.Errorf("fingerprint = %s", got)
	}
	p5 := strings.Replace(vectorWrap, `"p":4`, `"p":5`, 1)
	if got := soleFingerprint(t, p5); got != "6f73c5d56af4a30b207f8198fe0b29c5bfdcdd0b1c667662c37ea76c333271ee" {
		t.Errorf("fingerprint with p=5 = %s", got)
	}
}

func TestWrapFingerprintCoversEveryField(t *testing.T) {
	base := soleFingerprint(t, vectorWrap)
	for _, tc := range []struct{ name, from, to string }{
		{"kdf", `"kdf":"argon2id"`, `"kdf":"argon2i"`},
		{"v", `"v":1`, `"v":2`},
		{"m", `"m":131072`, `"m":131073`},
		{"t", `"t":3`, `"t":4`},
		{"p", `"p":4`, `"p":5`},
		{"salt", `"salt":"AAECAwQFBgcICQoLDA0ODw=="`, `"salt":"AAECAwQFBgcICQoLDA0ODg=="`},
		{"nonce", `"nonce":"EBESExQVFhcYGRobHB0eHyAhIiMkJSYn"`, `"nonce":"EBESExQVFhcYGRobHB0eHyAhIiMkJSYm"`},
		{"ct", `"ct":"KCkqKywtLi8wMTIzNDU2Nzg5Ojs8PT4/QEFCQ0RFRkdISUpLTE1OT1BRUlNUVVZX"`, `"ct":"KCkqKywtLi8wMTIzNDU2Nzg5Ojs8PT4/QEFCQ0RFRkdISUpLTE1OT1BRUlNUVVZY"`},
	} {
		changed := strings.Replace(vectorWrap, tc.from, tc.to, 1)
		if changed == vectorWrap {
			t.Fatalf("%s: replacement did not apply", tc.name)
		}
		if got := soleFingerprint(t, changed); got == base {
			t.Errorf("changing %s kept the fingerprint", tc.name)
		}
	}

	negative := strings.Replace(vectorWrap, `"v":1`, `"v":-1`, 1)
	var want bytes.Buffer
	want.WriteString("tessera-wrap\nargon2id\n-1\n131072\n3\n4\n")
	for i := range 88 {
		want.WriteByte(byte(i))
	}
	sum := sha256.Sum256(want.Bytes())
	if got := soleFingerprint(t, negative); got != hex.EncodeToString(sum[:]) {
		t.Errorf("fingerprint with v=-1 = %s, want %x", got, sum)
	}
}

func TestWrapFingerprintIgnoresUnknownMembers(t *testing.T) {
	base := soleFingerprint(t, vectorWrap)
	extra := strings.TrimSuffix(vectorWrap, "}") + `,"hint":"x","zz":[1,2]}`
	reordered := `{"ct":"KCkqKywtLi8wMTIzNDU2Nzg5Ojs8PT4/QEFCQ0RFRkdISUpLTE1OT1BRUlNUVVZX","nonce":"EBESExQVFhcYGRobHB0eHyAhIiMkJSYn","salt":"AAECAwQFBgcICQoLDA0ODw==","params":{"p":4,"t":3,"m":131072,"v":1},"kdf":"argon2id","type":"passphrase"}`
	for name, w := range map[string]string{"unknown members": extra, "member order": reordered} {
		if got := soleFingerprint(t, w); got != base {
			t.Errorf("%s changed the fingerprint: %s", name, got)
		}
	}
}

func TestOnlyPassphraseWrapsHaveFingerprints(t *testing.T) {
	params := Argon2Params{V: 1, M: 8, T: 1, P: 1}
	good := wrap{Type: passphraseType, KDF: kdfName, Params: &params, Salt: make([]byte, saltLen), Nonce: make([]byte, nonceLen), CT: make([]byte, 48)}
	if _, ok := wrapFingerprint(good); !ok {
		t.Fatal("a well-formed passphrase wrap must have a fingerprint")
	}
	for name, mutate := range map[string]func(*wrap){
		"secure enclave":     func(w *wrap) { w.Type = secureEnclaveType },
		"unknown type":       func(w *wrap) { w.Type = "fido2" },
		"15-byte salt":       func(w *wrap) { w.Salt = w.Salt[:15] },
		"missing salt":       func(w *wrap) { w.Salt = nil },
		"23-byte nonce":      func(w *wrap) { w.Nonce = w.Nonce[:23] },
		"kdf with line feed": func(w *wrap) { w.KDF = "argon2id\nx" },
		"unparsable params":  func(w *wrap) { w.paramsErr = errors.New("argon2 params missing \"p\"") },
		"missing params":     func(w *wrap) { w.Params = nil },
	} {
		w := good
		w.Salt = slices.Clone(good.Salt)
		w.Nonce = slices.Clone(good.Nonce)
		mutate(&w)
		if fp, ok := wrapFingerprint(w); ok {
			t.Errorf("%s: fingerprint %s, want none", name, fp)
		}
	}

	missingP := strings.Replace(vectorWrap, `,"p":4`, ``, 1)
	lfKDF := strings.Replace(vectorWrap, `"kdf":"argon2id"`, `"kdf":"argon2id\n"`, 1)
	shortSalt := strings.Replace(vectorWrap, `"salt":"AAECAwQFBgcICQoLDA0ODw=="`, `"salt":"AAECAwQFBgcICQoLDA0O"`, 1)
	se := `{"type":"secure-enclave","kdf":"se-keychain-v1","se_key":"CQkJCQkJCQkJCQkJCQkJCQ==","nonce":"AwMDAwMDAwMDAwMDAwMDAwMDAwMDAwMD","ct":"BAQEBAQEBAQEBAQEBAQEBAQEBAQEBAQEBAQEBAQEBAQEBAQEBAQEBAQEBAQEBAQE"}`
	e := envelopeWithWraps(t, se, `{"type":"fido2","blob":"AQ=="}`, missingP, lfKDF, shortSalt)
	if got := e.PassphraseWrapFingerprints(); len(got) != 0 {
		t.Errorf("fingerprints = %v, want none", got)
	}
}

func TestFingerprintsKeepWrapOrderWithoutDuplicates(t *testing.T) {
	other := strings.Replace(vectorWrap, `"p":4`, `"p":5`, 1)
	se := `{"type":"secure-enclave","kdf":"se-keychain-v1","se_key":"CQkJCQkJCQkJCQkJCQkJCQ==","nonce":"AwMDAwMDAwMDAwMDAwMDAwMDAwMDAwMD","ct":"BAQEBAQEBAQEBAQEBAQEBAQEBAQEBAQEBAQEBAQEBAQEBAQEBAQEBAQEBAQEBAQE"}`
	e := envelopeWithWraps(t, other, se, vectorWrap, other)
	want := []string{soleFingerprint(t, other), soleFingerprint(t, vectorWrap)}
	if got := e.PassphraseWrapFingerprints(); !slices.Equal(got, want) {
		t.Errorf("fingerprints = %v, want %v", got, want)
	}
}

func TestPayloadOpensWithItsKeyOnly(t *testing.T) {
	e, dek := lowCostEnvelope(t, accounts(), "pw")
	if !e.PayloadOpensWith(dek) {
		t.Error("the vault key must open the payload")
	}
	other := bytes.Repeat([]byte{0x43}, dekLen)
	if e.PayloadOpensWith(other) {
		t.Error("another key must not open the payload")
	}
	if e.PayloadOpensWith(dek[:dekLen-1]) {
		t.Error("a short key must not open the payload")
	}
	if e.PayloadOpensWith(nil) {
		t.Error("no key must not open the payload")
	}
	tampered := *e
	tampered.Payload.CT = slices.Clone(e.Payload.CT)
	tampered.Payload.CT[0] ^= 1
	if tampered.PayloadOpensWith(dek) {
		t.Error("a tampered payload must not open")
	}
}
