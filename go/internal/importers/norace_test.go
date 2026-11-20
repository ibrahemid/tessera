//go:build !race

package importers

// maxAllocPerSmallExport bounds the bytes one parse of a one-entry export
// allocates.
const maxAllocPerSmallExport = 4 << 10
