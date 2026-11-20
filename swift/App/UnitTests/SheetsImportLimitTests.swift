import XCTest
import TesseraCore
@testable import Tessera

final class SheetsImportLimitTests: XCTestCase {
    private var dir: URL!

    override func setUpWithError() throws {
        try super.setUpWithError()
        dir = FileManager.default.temporaryDirectory.appendingPathComponent("import-limit-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws {
        try? FileManager.default.removeItem(at: dir)
        try super.tearDownWithError()
    }

    private let github = "otpauth://totp/GitHub:octocat?secret=JBSWY3DPEHPK3PXP&issuer=GitHub"
    private let gitlab = "otpauth://totp/GitLab:octocat?secret=JBSWY3DPEHPK3PXP&issuer=GitLab"

    private func write(_ name: String, _ data: Data) throws -> URL {
        let url = dir.appendingPathComponent(name)
        try data.write(to: url)
        return url
    }

    /// A file of `size` zero bytes that takes no disk space.
    private func sparse(_ name: String, size: Int) throws -> URL {
        let url = dir.appendingPathComponent(name)
        XCTAssertTrue(FileManager.default.createFile(atPath: url.path, contents: nil))
        let handle = try FileHandle(forWritingTo: url)
        try handle.truncate(atOffset: UInt64(size))
        try handle.close()
        return url
    }

    func testFileOverTheLimitIsRefusedBeforeItIsRead() throws {
        let url = try sparse("big.json", size: Importers.maxInputBytes + 1)
        let handle = try FileHandle(forReadingFrom: url)
        defer { try? handle.close() }
        XCTAssertThrowsError(try InputFile.read(handle, fileName: "big.json", limit: .fileBytes)) {
            XCTAssertEqual($0 as? InputLimitError, InputLimitError(fileName: "big.json", limit: .fileBytes))
        }
        XCTAssertEqual(try handle.offset(), 0)
    }

    func testFileAtTheLimitIsRead() throws {
        let url = try sparse("full.json", size: Importers.maxInputBytes)
        XCTAssertEqual(try InputFile.read(url, limit: .fileBytes).count, Importers.maxInputBytes)
    }

    func testDirectoryIsNotReadAsAFile() {
        XCTAssertThrowsError(try InputFile.read(dir, limit: .fileBytes)) {
            XCTAssertEqual($0 as? InputFileError, .notARegularFile)
        }
    }

    func testImageDeclaringTooManyPixelsIsRefusedBeforeDecoding() throws {
        let height = InputLimit.maxImagePixels / 10_000 + 1
        let png = try Self.blankPNG(width: 10_000, height: height)
        XCTAssertLessThan(png.count, 8 * 1024)
        let url = try write("poster.png", png)
        XCTAssertThrowsError(try InputFile.image(at: url)) {
            XCTAssertEqual($0 as? InputLimitError, InputLimitError(fileName: "poster.png", limit: .imagePixels))
        }
        let scan = ImportScanner.scan([url])
        XCTAssertEqual(scan.failures.map(\.source), ["poster.png"])
        XCTAssertEqual(scan.failures.map(\.reason), [UserMessage.importReason(for: .imagePixels)])
    }

    func testImageAtThePixelLimitIsNotRefused() throws {
        let url = try write("edge.png", try Self.blankPNG(width: 8_000, height: InputLimit.maxImagePixels / 8_000))
        let image = try InputFile.image(at: url)
        XCTAssertEqual(image.width * image.height, InputLimit.maxImagePixels)
    }

    func testImageFileOverTheSizeLimitIsRefused() throws {
        let url = try sparse("huge.png", size: InputLimit.maxImageFileBytes + 1)
        XCTAssertThrowsError(try InputFile.image(at: url)) {
            XCTAssertEqual($0 as? InputLimitError, InputLimitError(fileName: "huge.png", limit: .imageBytes))
        }
        let scan = ImportScanner.scan([url])
        XCTAssertEqual(scan.failures.map(\.source), ["huge.png"])
        XCTAssertEqual(scan.failures.map(\.reason), [UserMessage.importReason(for: .imageBytes)])
    }

    func testBatchImportsTheOtherFilesPastARefusedOne() throws {
        let first = try write("first.txt", Data(github.utf8))
        let big = try sparse("big.txt", size: Importers.maxInputBytes + 1)
        let last = try write("last.txt", Data(gitlab.utf8))
        let scan = ImportScanner.scan([first, big, last])
        XCTAssertEqual(scan.accounts.map(\.issuer), ["GitHub", "GitLab"])
        XCTAssertEqual(scan.failures.map(\.source), ["big.txt"])
        XCTAssertEqual(scan.failures.map(\.reason), [UserMessage.importReason(for: .fileBytes)])
    }

    func testRefusalsNameTheLimit() {
        XCTAssertEqual(UserMessage.importReason(for: .fileBytes), "This file is over the 64 MiB size limit.")
        XCTAssertEqual(UserMessage.importReason(for: .imageBytes),
                       "This image is over the 32 MiB size limit. Crop it to the QR code.")
        XCTAssertEqual(UserMessage.importReason(for: .imagePixels),
                       "This image is over the 40-megapixel limit. Crop it to the QR code.")
    }

    func testRefusalsNameTheFile() {
        let refused: Error = InputLimitError(fileName: "backup.json", limit: .fileBytes)
        XCTAssertEqual(UserMessage.text(for: refused, context: .restore), "backup.json is over the 64 MiB size limit.")
        XCTAssertEqual(UserMessage.text(for: InputLimitError(fileName: "a.png", limit: .imageBytes)),
                       "a.png is over the 32 MiB size limit for images. Crop it to the QR code.")
        XCTAssertEqual(UserMessage.text(for: InputLimitError(fileName: "a.png", limit: .imagePixels)),
                       "a.png is over the 40-megapixel limit for images. Crop it to the QR code.")
    }

    /// A valid 1-bit grayscale PNG with every pixel black. The pixel rows
    /// compress to a few kilobytes, so a large declared size stays a small file.
    private static func blankPNG(width: Int, height: Int) throws -> Data {
        let rows = Data(count: ((width + 7) / 8 + 1) * height)
        let deflated = try (rows as NSData).compressed(using: .zlib) as Data
        var header = bigEndian(width) + bigEndian(height)
        header.append(contentsOf: [1, 0, 0, 0, 0])
        return Data([0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A])
            + chunk("IHDR", header)
            + chunk("IDAT", Data([0x78, 0x9C]) + deflated + bigEndian(Int(adler32(rows))))
            + chunk("IEND", Data())
    }

    private static func chunk(_ type: String, _ body: Data) -> Data {
        let typed = Data(type.utf8) + body
        return bigEndian(body.count) + typed + bigEndian(Int(crc32(typed)))
    }

    private static func bigEndian(_ value: Int) -> Data {
        withUnsafeBytes(of: UInt32(value).bigEndian) { Data($0) }
    }

    private static func crc32(_ data: Data) -> UInt32 {
        var crc: UInt32 = 0xFFFF_FFFF
        for byte in data {
            crc ^= UInt32(byte)
            for _ in 0..<8 { crc = crc & 1 == 1 ? (crc >> 1) ^ 0xEDB8_8320 : crc >> 1 }
        }
        return ~crc
    }

    private static func adler32(_ data: Data) -> UInt32 {
        var a: UInt32 = 1, b: UInt32 = 0
        data.withUnsafeBytes { bytes in
            for byte in bytes { a = (a + UInt32(byte)) % 65_521; b = (b + a) % 65_521 }
        }
        return b << 16 | a
    }
}
