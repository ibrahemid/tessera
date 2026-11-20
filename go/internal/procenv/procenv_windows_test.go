package procenv

import (
	"strings"
	"testing"
)

func TestChildOmitsPassphraseSetInAnyCase(t *testing.T) {
	t.Setenv("tessera_passphrase", "hunter2")
	t.Setenv("Tessera_New_Passphrase", "next")
	for _, kv := range Child() {
		name, _, _ := strings.Cut(kv, "=")
		if strings.EqualFold(name, "TESSERA_PASSPHRASE") || strings.EqualFold(name, "TESSERA_NEW_PASSPHRASE") {
			t.Fatalf("Child kept %s", name)
		}
	}
}
