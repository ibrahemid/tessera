import Darwin
import Foundation
import ImageIO
import TesseraCore

/// An input limit from `/spec/otpauth.md` (input limits), enforced before a
/// user-chosen file is decoded.
enum InputLimit: Equatable, Sendable {
    /// Bytes in a text, JSON, CSV or archive file.
    case fileBytes
    /// Bytes in an image file.
    case imageBytes
    /// The width times height an image header declares.
    case imagePixels

    static let maxImageFileBytes = 32 << 20
    static let maxImagePixels = 40_000_000

    var value: Int {
        switch self {
        case .fileBytes: Importers.maxInputBytes
        case .imageBytes: Self.maxImageFileBytes
        case .imagePixels: Self.maxImagePixels
        }
    }
}

/// A file refused by an input limit.
struct InputLimitError: Error, Equatable {
    let fileName: String
    let limit: InputLimit
}

enum InputFileError: Error, Equatable {
    /// A directory, pipe or device rather than a regular file.
    case notARegularFile
    /// The image header has no readable dimensions, or the image does not decode.
    case unreadableImage
}

/// Reads user-chosen files within the input limits.
enum InputFile {
    /// The contents of `url`, or `InputLimitError` when it holds more than
    /// `limit` bytes. The size on disk is checked before reading, and the read
    /// stops one byte past the limit, so a file that grows after the check is
    /// refused too.
    static func read(_ url: URL, limit: InputLimit) throws -> Data {
        let fd = open(url.path, O_RDONLY | O_NONBLOCK | O_CLOEXEC)
        guard fd >= 0 else { throw posixError(errno) }
        let handle = FileHandle(fileDescriptor: fd, closeOnDealloc: true)
        defer { try? handle.close() }
        return try read(handle, fileName: url.lastPathComponent, limit: limit)
    }

    /// The rest of `handle`, read from its current offset, which the size
    /// check assumes is the start of the file.
    static func read(_ handle: FileHandle, fileName: String, limit: InputLimit) throws -> Data {
        var info = stat()
        guard fstat(handle.fileDescriptor, &info) == 0 else { throw posixError(errno) }
        guard info.st_mode & S_IFMT == S_IFREG else { throw InputFileError.notARegularFile }
        let cap = limit.value
        guard info.st_size <= Int64(cap) else { throw InputLimitError(fileName: fileName, limit: limit) }
        let data = try handle.read(upToCount: cap + 1) ?? Data()
        guard data.count <= cap else { throw InputLimitError(fileName: fileName, limit: limit) }
        return data
    }

    /// The first frame of the image at `url`. The file size and the dimensions
    /// its header declares are checked before any pixels are decoded.
    static func image(at url: URL) throws -> CGImage {
        let data = try read(url, limit: .imageBytes)
        guard let source = CGImageSourceCreateWithData(data as CFData, nil),
              let properties = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any],
              let width = properties[kCGImagePropertyPixelWidth] as? Int,
              let height = properties[kCGImagePropertyPixelHeight] as? Int,
              width > 0, height > 0 else { throw InputFileError.unreadableImage }
        let (pixels, overflow) = width.multipliedReportingOverflow(by: height)
        guard !overflow, pixels <= InputLimit.imagePixels.value else {
            throw InputLimitError(fileName: url.lastPathComponent, limit: .imagePixels)
        }
        guard let image = CGImageSourceCreateImageAtIndex(source, 0, nil) else {
            throw InputFileError.unreadableImage
        }
        return image
    }

    private static func posixError(_ code: Int32) -> POSIXError {
        POSIXError(POSIXErrorCode(rawValue: code) ?? .EIO)
    }
}
