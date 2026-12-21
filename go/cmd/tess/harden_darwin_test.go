//go:build !tess_debug

package main

import (
	"fmt"
	"os"
	"os/exec"
	"testing"

	"github.com/ibrahemid/tessera/go/internal/procenv"
	"golang.org/x/sys/unix"
)

const hardenChildEnv = "TESSERA_HARDEN_CHILD_TEST"

func TestHardenProcessDeniesDebuggerInChild(t *testing.T) {
	if os.Getenv(hardenChildEnv) == "1" {
		if err := denyDebugger(); err != nil {
			fmt.Fprintf(os.Stderr, "deny debugger: %v\n", err)
			os.Exit(3)
		}
		hardenProcess()
		var lim unix.Rlimit
		if err := unix.Getrlimit(unix.RLIMIT_CORE, &lim); err != nil || lim.Cur != 0 || lim.Max != 0 {
			fmt.Fprintf(os.Stderr, "core limit = %d/%d (%v), want 0/0\n", lim.Cur, lim.Max, err)
			os.Exit(4)
		}
		os.Exit(0)
	}
	exe, err := os.Executable()
	if err != nil {
		t.Fatal(err)
	}
	cmd := exec.Command(exe, "-test.run=^TestHardenProcessDeniesDebuggerInChild$", "-test.count=1")
	cmd.Env = append(procenv.Child(), hardenChildEnv+"=1")
	if out, err := cmd.CombinedOutput(); err != nil {
		t.Fatalf("hardened child: %v\n%s", err, out)
	}
}
