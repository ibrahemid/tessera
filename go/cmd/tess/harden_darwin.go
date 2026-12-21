//go:build !tess_debug

package main

import "golang.org/x/sys/unix"

func denyDebugger() error {
	return unix.PtraceDenyAttach()
}
