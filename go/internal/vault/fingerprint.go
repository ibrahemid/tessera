package vault

import (
	"crypto/sha256"
	"encoding/hex"
	"slices"
	"strconv"
	"strings"
)

const fingerprintLabel = "tessera-wrap"

// PassphraseWrapFingerprints returns the fingerprint of each passphrase wrap
// that has one, in wrap order, each once.
func (e *Envelope) PassphraseWrapFingerprints() []string {
	out := []string{}
	for _, w := range e.Wraps {
		fp, ok := wrapFingerprint(w)
		if ok && !slices.Contains(out, fp) {
			out = append(out, fp)
		}
	}
	return out
}

// PayloadOpensWith reports whether dek decrypts the payload. The accounts are
// not decoded and the plaintext is zeroed.
func (e *Envelope) PayloadOpensWith(dek []byte) bool {
	pt, err := open(dek, e.Payload)
	if err != nil {
		return false
	}
	clear(pt)
	return true
}

func wrapFingerprint(w wrap) (string, bool) {
	switch {
	case w.Type != passphraseType,
		strings.Contains(w.KDF, "\n"),
		w.paramsErr != nil,
		w.Params == nil,
		len(w.Salt) != saltLen,
		len(w.Nonce) != nonceLen:
		return "", false
	}
	h := sha256.New()
	for _, field := range []string{
		fingerprintLabel,
		w.KDF,
		strconv.Itoa(w.Params.V),
		strconv.FormatUint(uint64(w.Params.M), 10),
		strconv.FormatUint(uint64(w.Params.T), 10),
		strconv.FormatUint(uint64(w.Params.P), 10),
	} {
		h.Write([]byte(field))
		h.Write([]byte{'\n'})
	}
	h.Write(w.Salt)
	h.Write(w.Nonce)
	h.Write(w.CT)
	return hex.EncodeToString(h.Sum(nil)), true
}
