package migration

import (
	"errors"
	"runtime"
	"strings"
	"testing"

	"google.golang.org/protobuf/encoding/protowire"

	"github.com/ibrahemid/tessera/go/internal/account"
)

func capParam(secret string) []byte {
	var p []byte
	p = protowire.AppendTag(p, paramSecret, protowire.BytesType)
	p = protowire.AppendString(p, secret)
	p = protowire.AppendTag(p, paramName, protowire.BytesType)
	p = protowire.AppendString(p, "a")
	p = protowire.AppendTag(p, paramType, protowire.VarintType)
	return protowire.AppendVarint(p, uint64(typeTOTP))
}

func capPayload(params ...[]byte) []byte {
	var b []byte
	for _, p := range params {
		b = protowire.AppendTag(b, fieldOtpParameters, protowire.BytesType)
		b = protowire.AppendBytes(b, p)
	}
	return b
}

func capParams(n int) [][]byte {
	out := make([][]byte, n)
	for i := range out {
		out[i] = capParam("0123456789")
	}
	return out
}

func TestParseLimitFailsAtTheFirstParameterPastTheLimit(t *testing.T) {
	const limit = 3
	got, err := ParseLimit(payloadURI(capPayload(capParams(limit)...)), limit)
	if err != nil || len(got) != limit {
		t.Fatalf("at the limit: err=%v accounts=%d", err, len(got))
	}
	got, err = ParseLimit(payloadURI(capPayload(capParams(limit+1)...)), limit)
	if !errors.Is(err, account.ErrTooMany) || got != nil {
		t.Fatalf("past the limit: err=%v accounts=%d", err, len(got))
	}
	after := append(capParams(limit+1), capParam(""))
	if _, err := ParseLimit(payloadURI(capPayload(after...)), limit); !errors.Is(err, account.ErrTooMany) {
		t.Fatalf("an empty secret after the cap: err=%v, want the cap", err)
	}
	at := append(capParams(limit), capParam(""), capParams(1)[0])
	_, err = ParseLimit(payloadURI(capPayload(at...)), limit)
	if err == nil || err.Error() != "migration: otp parameter 3: empty secret" {
		t.Fatalf("an empty secret in the place of the first account past the cap: err=%v", err)
	}
	before := append([][]byte{capParams(1)[0], capParam("")}, capParams(limit)...)
	_, err = ParseLimit(payloadURI(capPayload(before...)), limit)
	if err == nil || err.Error() != "migration: otp parameter 1: empty secret" {
		t.Fatalf("an empty secret before the cap: err=%v", err)
	}
	wire := append(capPayload(capParams(limit+1)...), 0x0a, 0x05)
	_, err = ParseLimit(payloadURI(wire), limit)
	if err == nil || err.Error() != "migration: malformed otp_parameters: unexpected EOF" {
		t.Fatalf("a wire error after the cap: err=%v", err)
	}
}

func allocatedBytes(fn func()) uint64 {
	var before, after runtime.MemStats
	runtime.GC()
	runtime.ReadMemStats(&before)
	fn()
	runtime.ReadMemStats(&after)
	return after.TotalAlloc - before.TotalAlloc
}

func TestParseFailsPastMaxPerInput(t *testing.T) {
	got, err := Parse(payloadURI(capPayload(capParams(account.MaxPerInput)...)))
	if err != nil || len(got) != account.MaxPerInput {
		t.Fatalf("at the cap: err=%v accounts=%d", err, len(got))
	}
	got, err = Parse(payloadURI(capPayload(capParams(account.MaxPerInput + 1)...)))
	if !errors.Is(err, account.ErrTooMany) || got != nil {
		t.Fatalf("past the cap: err=%v accounts=%d", err, len(got))
	}
	if err.Error() != "input has more than 100000 accounts" || strings.Contains(err.Error(), "otpauth-migration") {
		t.Fatalf("error text %q", err)
	}
}

func TestParametersPastTheCapCostOnlyTheirInputBytes(t *testing.T) {
	small := payloadURI(capPayload(capParams(2 * account.MaxPerInput)...))
	large := payloadURI(capPayload(capParams(4 * account.MaxPerInput)...))
	var err error
	smallAlloc := allocatedBytes(func() { _, err = Parse(small) })
	if !errors.Is(err, account.ErrTooMany) {
		t.Fatalf("err = %v", err)
	}
	largeAlloc := allocatedBytes(func() { _, err = Parse(large) })
	if !errors.Is(err, account.ErrTooMany) {
		t.Fatalf("err = %v", err)
	}
	if grew, budget := int64(largeAlloc)-int64(smallAlloc), int64(3*(len(large)-len(small))); grew > budget {
		t.Fatalf("%d more input bytes past the cap allocated %d more bytes, over %d", len(large)-len(small), grew, budget)
	}
}
