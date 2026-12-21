import XCTest
import AppKit
import ImageIO
import UniformTypeIdentifiers
import TesseraCore
import TesseraArgon2
@testable import Tessera

final class SheetsImportScannerTests: XCTestCase {
    private var dir: URL!

    override func setUpWithError() throws {
        try super.setUpWithError()
        dir = FileManager.default.temporaryDirectory.appendingPathComponent("sheets-import-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws {
        try? FileManager.default.removeItem(at: dir)
        try super.tearDownWithError()
    }

    private let uri = "otpauth://totp/GitHub:octocat?secret=JBSWY3DPEHPK3PXP&issuer=GitHub"

    private func write(_ name: String, _ data: Data) throws -> URL {
        let url = dir.appendingPathComponent(name)
        try data.write(to: url)
        return url
    }

    private func writePNG(_ name: String, _ image: CGImage) throws -> URL {
        let url = dir.appendingPathComponent(name)
        let dest = try XCTUnwrap(CGImageDestinationCreateWithURL(url as CFURL, UTType.png.identifier as CFString, 1, nil))
        CGImageDestinationAddImage(dest, image, nil)
        XCTAssertTrue(CGImageDestinationFinalize(dest))
        return url
    }

    /// A white canvas with `content` drawn in the middle, so a QR code has a quiet zone.
    private func canvas(side: Int, content: CGImage? = nil) throws -> CGImage {
        let ctx = try XCTUnwrap(CGContext(data: nil, width: side, height: side, bitsPerComponent: 8, bytesPerRow: 0,
                                          space: CGColorSpaceCreateDeviceRGB(),
                                          bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
        ctx.setFillColor(NSColor.white.cgColor)
        ctx.fill(CGRect(x: 0, y: 0, width: side, height: side))
        if let content {
            let x = (side - content.width) / 2, y = (side - content.height) / 2
            ctx.draw(content, in: CGRect(x: x, y: y, width: content.width, height: content.height))
        }
        return try XCTUnwrap(ctx.makeImage())
    }

    func testTextFileWithLinkImports() throws {
        let url = try write("codes.txt", Data((uri + "\n").utf8))
        let scan = ImportScanner.scan([url])
        XCTAssertEqual(scan.accounts.map(\.issuer), ["GitHub"])
        XCTAssertTrue(scan.failures.isEmpty)
        XCTAssertTrue(scan.backups.isEmpty)
    }

    func testEmptyFileIsAFailure() throws {
        let url = try write("empty.txt", Data())
        let scan = ImportScanner.scan([url])
        XCTAssertTrue(scan.accounts.isEmpty)
        XCTAssertEqual(scan.failures.map(\.source), ["empty.txt"])
        XCTAssertEqual(scan.failures.first?.kind, .item)
    }

    func testBadLineIsReportedWithFileAndLine() throws {
        let url = try write("mixed.txt", Data("\(uri)\notpauth://totp/Bad?secret=1\n".utf8))
        let scan = ImportScanner.scan([url])
        XCTAssertEqual(scan.accounts.count, 1)
        XCTAssertEqual(scan.failures.map(\.source), ["mixed.txt line 2"])
    }

    func testTesseraBackupIsRecognised() throws {
        let sample = Account(id: "1", type: .totp, issuer: "GitHub", account: "a", secret: Data("12345678901234567890".utf8))
        let data = try Envelope.create(accounts: [sample], passphrase: "correct-horse", argon2: Argon2Reference()).encoded()
        let url = try write("tessera-backup.json", data)
        let scan = ImportScanner.scan([url])
        XCTAssertEqual(scan.backups, [url])
        XCTAssertTrue(scan.accounts.isEmpty)
        XCTAssertTrue(scan.failures.isEmpty)
    }

    func testQRImageImports() throws {
        let qr = try XCTUnwrap(QRImage.generate(from: uri, scale: 8)?.cgImage(forProposedRect: nil, context: nil, hints: nil))
        let url = try writePNG("qr.png", try canvas(side: qr.width + 160, content: qr))
        let scan = ImportScanner.scan([url])
        XCTAssertEqual(scan.accounts.map(\.account), ["octocat"])
        XCTAssertTrue(scan.failures.isEmpty)
    }

    func testImageWithoutQRIsANoQRFailure() throws {
        let url = try writePNG("blank.png", try canvas(side: 120))
        let scan = ImportScanner.scan([url])
        XCTAssertTrue(scan.accounts.isEmpty)
        XCTAssertEqual(scan.failures.map(\.kind), [.noQR])
    }

    func testProgressReportsEachFileAndBatchContinuesPastFailures() throws {
        let missing = dir.appendingPathComponent("missing.txt")
        let good = try write("codes.txt", Data(uri.utf8))
        let empty = try write("empty.txt", Data())
        let counts = Counts()
        let scan = ImportScanner.scan([missing, good, empty]) { counts.append($0) }
        XCTAssertEqual(counts.values, [1, 2, 3])
        XCTAssertEqual(scan.accounts.count, 1)
        XCTAssertEqual(scan.failures.map(\.source), ["missing.txt", "empty.txt"])
    }

    private func link(_ n: Int) -> String {
        "otpauth://totp/Site\(n):me\(n)?secret=JBSWY3DPEHPK3PXP&issuer=Site\(n)"
    }

    /// QR codes of `payloads` side by side on one white canvas.
    private func codesImage(_ payloads: [String]) throws -> CGImage {
        let codes = try payloads.map {
            try XCTUnwrap(QRImage.generate(from: $0, scale: 6)?.cgImage(forProposedRect: nil, context: nil, hints: nil))
        }
        let cell = try XCTUnwrap(codes.map(\.width).max()) + 80
        let ctx = try XCTUnwrap(CGContext(data: nil, width: cell * codes.count, height: cell, bitsPerComponent: 8,
                                          bytesPerRow: 0, space: CGColorSpaceCreateDeviceRGB(),
                                          bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
        ctx.setFillColor(NSColor.white.cgColor)
        ctx.fill(CGRect(x: 0, y: 0, width: cell * codes.count, height: cell))
        for (i, code) in codes.enumerated() {
            ctx.draw(code, in: CGRect(x: i * cell + 40, y: 40, width: code.width, height: code.height))
        }
        return try XCTUnwrap(ctx.makeImage())
    }

    func testImageWithMoreCodesThanTheLimitImportsNothing() throws {
        let url = try writePNG("codes.png", try codesImage([link(1), link(2), link(3)]))
        XCTAssertEqual(ImportScanner.scan([url], accountLimit: 3).accounts.count, 3)

        let scan = ImportScanner.scan([url], accountLimit: 2)
        XCTAssertTrue(scan.accounts.isEmpty)
        XCTAssertEqual(scan.failures.map(\.source), ["codes.png"])
        XCTAssertEqual(scan.failures.map(\.reason), [UserMessage.tooManyAccounts])
    }

    func testRunOverTheLimitStopsThereAndImportsNothing() throws {
        let backup = try write("tessera-backup.json", try Envelope.create(
            accounts: [Account(id: "1", type: .totp, issuer: "GitHub", account: "a", secret: Data("12345678901234567890".utf8))],
            passphrase: "correct-horse", argon2: Argon2Reference()).encoded())
        let first = try write("first.txt", Data([link(1), link(2), "not a code"].joined(separator: "\n").utf8))
        let second = try write("second.txt", Data([link(3), link(4)].joined(separator: "\n").utf8))
        let third = try write("third.txt", Data(link(5).utf8))
        let counts = Counts()
        let scan = ImportScanner.scan([backup, first, second, third], accountLimit: 3) { counts.append($0) }
        XCTAssertEqual(counts.values, [1, 2])
        XCTAssertTrue(scan.accounts.isEmpty)
        XCTAssertTrue(scan.backups.isEmpty)
        XCTAssertEqual(scan.failures.map(\.source), ["second.txt"])
        XCTAssertEqual(scan.failures.map(\.reason), [UserMessage.tooManyAccounts])
    }

    func testFileOverTheAccountCapImportsNothing() throws {
        let keys = String(repeating: "JBSWY3DPEHPK3PXP\n", count: Account.maxPerInput + 1)
        let url = try write("keys.txt", Data(keys.utf8))
        let scan = ImportScanner.scan([url])
        XCTAssertTrue(scan.accounts.isEmpty)
        XCTAssertEqual(scan.failures.map(\.source), ["keys.txt"])
        XCTAssertEqual(scan.failures.map(\.reason), [UserMessage.tooManyAccounts])
    }

    func testRunListsTheFirstHundredProblemsAndCountsTheRest() throws {
        let bad = Array(repeating: "not a code", count: 60).joined(separator: "\n")
        let a = try write("a.txt", Data((link(1) + "\n" + bad).utf8))
        let b = try write("b.txt", Data(bad.utf8))
        let c = try write("c.txt", Data(Array(repeating: "not a code", count: 130).joined(separator: "\n").utf8))
        let scan = ImportScanner.scan([a, b, c])
        XCTAssertEqual(scan.accounts.count, 1)
        XCTAssertEqual(scan.problems.listed.count, InputDetect.maxItemErrors)
        XCTAssertEqual(scan.problems.unlisted, 60 + 60 + 130 - InputDetect.maxItemErrors)
        XCTAssertEqual(scan.failures.first?.source, "a.txt line 2")
        XCTAssertEqual(scan.failures.last?.source, "b.txt line 40")
        XCTAssertEqual(Set(scan.failures.map(\.reason)), [UserMessage.importReason(for: .unrecognizedInput)])
    }

    func testFileReasonsAreTheAppWording() throws {
        let link = try write("links.txt", Data("otpauth://totp/Bad?secret=1".utf8))
        let aegis = try write("aegis.json", Data(#"{"db":"c2VjcmV0"}"#.utf8))
        let scan = ImportScanner.scan([link, aegis])
        XCTAssertEqual(scan.failures.map(\.source), ["links.txt line 1", "aegis.json"])
        XCTAssertEqual(scan.failures.map(\.reason), [UserMessage.importReason(for: .invalidLink(.invalidSetupKey)),
                                                      UserMessage.importReason(for: .encryptedExport(.aegis))])
    }

    func testCodesOfOneImageAreNamedByNumber() throws {
        let url = try writePNG("two.png", try codesImage(["otpauth://totp/A?secret=1", "otpauth://totp/B?secret=1"]))
        let scan = ImportScanner.scan([url])
        XCTAssertEqual(scan.failures.map(\.source).sorted(), ["two.png (QR 1)", "two.png (QR 2)"])
        XCTAssertEqual(Set(scan.failures.map(\.reason)), [UserMessage.importReason(for: .invalidLink(.invalidSetupKey))])
    }
}

private final class Counts: @unchecked Sendable {
    private let lock = NSLock()
    private var stored: [Int] = []
    func append(_ n: Int) { lock.withLock { stored.append(n) } }
    var values: [Int] { lock.withLock { stored } }
}

final class SheetsImportSummaryTests: XCTestCase {
    private func failure(_ kind: ImportItemFailure.Kind = .item) -> ImportItemFailure {
        ImportItemFailure(source: "a.png", reason: "No QR code found.", kind: kind)
    }

    func testCleanAddNeedsNoReview() {
        XCTAssertFalse(ImportSummary(added: 2, duplicates: 0, failures: []).needsReview)
        XCTAssertFalse(ImportSummary(added: 0, duplicates: 2, failures: []).needsReview)
    }

    func testAnyFailureNeedsReview() {
        XCTAssertTrue(ImportSummary(added: 3, duplicates: 0, failures: [failure()]).needsReview)
    }

    func testNothingImportedNeedsReview() {
        XCTAssertTrue(ImportSummary(added: 0, duplicates: 0, failures: []).needsReview)
    }

    func testLineCountsImagesWithoutQR() {
        let s = ImportSummary(added: 1, duplicates: 1, failures: [failure(.noQR), failure(.noQR), failure()])
        XCTAssertEqual(s.line,
                       "Added 1 account and skipped 1 duplicate. 2 images had no QR code and 1 item couldn’t be imported.")
    }

    func testLineIsOnePhraseWhenOnlyOneThingHappened() {
        XCTAssertEqual(ImportSummary(added: 3, duplicates: 0, failures: []).line, "Added 3 accounts")
        XCTAssertEqual(ImportSummary(added: 0, duplicates: 2, failures: []).line, "Skipped 2 duplicates")
        XCTAssertEqual(ImportSummary(added: 0, duplicates: 0, failures: [failure()]).line, "1 item couldn’t be imported")
        XCTAssertEqual(ImportSummary(added: 0, duplicates: 0, failures: []).line, "No accounts added")
    }

    func testLineWithEveryProblemListedHasNoCount() {
        let s = ImportSummary(added: 2, duplicates: 0, failures: Array(repeating: failure(), count: InputDetect.maxItemErrors))
        XCTAssertEqual(s.failures.count, InputDetect.maxItemErrors)
        XCTAssertEqual(s.line, "Added 2 accounts. 100 items couldn’t be imported.")
        XCTAssertNil(s.listNote)
    }

    func testListNoteSaysOnceHowManyProblemsAreListed() {
        var problems = ImportProblems(Array(repeating: failure(), count: InputDetect.maxItemErrors - 1))
        problems.add(failure(.noQR))
        problems.add(failure(.noQR))
        problems.add(failure())
        let s = ImportSummary(added: 1, duplicates: 0, problems: problems)
        XCTAssertEqual(s.failures.count, InputDetect.maxItemErrors)
        XCTAssertEqual(s.line, "Added 1 account. 2 images had no QR code and 100 items couldn’t be imported.")
        XCTAssertEqual(s.listNote, "Showing the first 100.")
    }

    func testCountedItemErrorsAreNotListed() {
        let report = InputDetect.parseTextReport(Array(repeating: "not a code", count: 130).joined(separator: "\n"))
        var problems = ImportProblems()
        problems.add(report.errors, omitted: report.omittedErrors) { "Line \($0.line)" }
        let s = ImportSummary(added: 0, duplicates: 0, problems: problems)
        XCTAssertEqual(s.failures.map(\.source).last, "Line 100")
        XCTAssertEqual(s.line, "130 items couldn’t be imported")
        XCTAssertEqual(s.listNote, "Showing the first 100.")
    }
}

final class SheetsImportProgressTests: XCTestCase {
    @MainActor
    func testProgressText() {
        XCTAssertEqual(ImportProgressView.text(for: ImportProgress(done: 0, total: 1)), "Reading 1 file…")
        XCTAssertEqual(ImportProgressView.text(for: ImportProgress(done: 0, total: 3)), "Reading 1 of 3 files…")
        XCTAssertEqual(ImportProgressView.text(for: ImportProgress(done: 3, total: 3)), "Reading 3 of 3 files…")
        XCTAssertEqual(ImportProgressView.text(for: ImportProgress(done: 1, total: 3, isStopping: true)), "Stopping…")
    }
}
