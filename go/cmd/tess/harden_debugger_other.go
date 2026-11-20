//go:build unix && !linux && (!darwin || tess_debug)

package main

func denyDebugger() error { return nil }
