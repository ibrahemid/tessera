//go:build race

package importers

// maxAllocPerSmallExport bounds the bytes one parse of a one-entry export
// allocates. The race detector drops some sync.Pool puts and allocates more.
const maxAllocPerSmallExport = 8 << 10
