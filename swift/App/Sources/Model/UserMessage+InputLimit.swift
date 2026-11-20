import Foundation

extension UserMessage {
    /// A refused file, named.
    static func text(for e: InputLimitError) -> String {
        switch e.limit {
        case .fileBytes: "\(e.fileName) is over the \(mebibytes(.fileBytes)) MiB size limit."
        case .imageBytes: "\(e.fileName) is over the \(mebibytes(.imageBytes)) MiB size limit for images. \(cropToCode)"
        case .imagePixels: "\(e.fileName) is over the \(megapixels)-megapixel limit for images. \(cropToCode)"
        }
    }

    /// A refused file in the import report, whose row already names the file.
    static func importReason(for limit: InputLimit) -> String {
        switch limit {
        case .fileBytes: "This file is over the \(mebibytes(.fileBytes)) MiB size limit."
        case .imageBytes: "This image is over the \(mebibytes(.imageBytes)) MiB size limit. \(cropToCode)"
        case .imagePixels: "This image is over the \(megapixels)-megapixel limit. \(cropToCode)"
        }
    }

    private static let cropToCode = "Crop it to the QR code."

    private static func mebibytes(_ limit: InputLimit) -> Int { limit.value >> 20 }

    private static var megapixels: Int { InputLimit.imagePixels.value / 1_000_000 }
}
