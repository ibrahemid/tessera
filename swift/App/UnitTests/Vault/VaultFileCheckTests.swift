import Foundation
import XCTest
import TesseraCore
@testable import Tessera

final class VaultFileCheckTests: XCTestCase {
    func testOverCapFileNamesTheSizeLimit() throws {
        let url = try makeScratchDirectory().appendingPathComponent("huge.json")
        XCTAssertTrue(FileManager.default.createFile(atPath: url.path, contents: nil))
        let handle = try FileHandle(forWritingTo: url)
        try handle.truncate(atOffset: UInt64(InputLimit.fileBytes.value) + 1)
        try handle.close()

        XCTAssertEqual(AppModel.vaultFileProblem(at: url),
                       UserMessage.text(for: InputLimitError(fileName: "huge.json", limit: .fileBytes)))
    }

    func testFileAtTheCapIsReadAndJudgedByItsContents() throws {
        let url = try makeScratchDirectory().appendingPathComponent("full.json")
        XCTAssertTrue(FileManager.default.createFile(atPath: url.path, contents: nil))
        let handle = try FileHandle(forWritingTo: url)
        try handle.truncate(atOffset: UInt64(InputLimit.fileBytes.value))
        try handle.close()

        XCTAssertEqual(AppModel.vaultFileProblem(at: url), UserMessage.notAVault)
    }

    func testFileThatIsNotAVaultIsReportedAsSuch() throws {
        let url = try makeScratchDirectory().appendingPathComponent("notes.json")
        try Data(#"{"hello":"world"}"#.utf8).write(to: url)

        XCTAssertEqual(AppModel.vaultFileProblem(at: url), UserMessage.notAVault)
    }

    func testAVaultFromANewerTesseraAsksForAnUpdate() throws {
        let url = try makeScratchDirectory().appendingPathComponent("vault.json")
        try VaultFiles.newerFormat().write(to: url)

        XCTAssertEqual(AppModel.vaultFileProblem(at: url), UserMessage.newerFormat("vault.json"))
    }

    func testMissingFileIsReportedAsNotAVault() throws {
        let url = try makeScratchDirectory().appendingPathComponent("gone.json")

        XCTAssertEqual(AppModel.vaultFileProblem(at: url), UserMessage.notAVault)
    }

    func testVaultFileHasNoProblem() throws {
        let url = try makeScratchDirectory().appendingPathComponent("vault.json")
        let (envelope, _) = try VaultFiles.makeEnvelope()
        try envelope.encoded().write(to: url)

        XCTAssertNil(AppModel.vaultFileProblem(at: url))
    }
}
