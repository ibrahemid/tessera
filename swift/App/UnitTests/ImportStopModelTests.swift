import XCTest
import TesseraCore
@testable import Tessera

@MainActor
final class ImportStopModelTests: XCTestCase {
    private func writeFiles(_ count: Int) throws -> [URL] {
        let dir = try makeTemporaryDirectory("import-stop")
        return try (0..<count).map { i in
            let url = dir.appendingPathComponent("file\(i).txt")
            let secret = Base32.encodeNoPad(Data((0..<20).map { UInt8((i * 20 + $0) & 0xFF) }))
            try Data("otpauth://totp/Site\(i):me\(i)?secret=\(secret)&issuer=Site\(i)\n".utf8).write(to: url)
            return url
        }
    }

    private struct ImportEndedEarly: Error {}

    /// Main actor turns run in order, so this returns before the import
    /// finishes the file after `done`.
    private func waitForProgress(_ model: AppModel, done: Int) async throws {
        while model.importProgress == nil { await Task.yield() }
        while let progress = model.importProgress, progress.done < done { await Task.yield() }
        guard model.importProgress != nil else { throw ImportEndedEarly() }
    }

    func testStopAfterSomeFilesLeavesTheVaultUnchanged() async throws {
        let rig = try makeModelRig()
        let model = try await rig.openedModel()
        let urls = try writeFiles(4)
        let ids = model.vaultAccounts.map(\.id)
        let bytes = try Data(contentsOf: rig.vaultURL)

        let running = Task { await model.importFiles(urls) }
        try await waitForProgress(model, done: 1)
        model.stopImport()
        XCTAssertEqual(model.importProgress?.isStopping, true)
        XCTAssertEqual(ImportProgressView.text(for: try XCTUnwrap(model.importProgress)), "Stopping…")
        let result = await running.value
        await model.settlePendingCommits()

        XCTAssertEqual(result, ImportResult(stopped: true))
        XCTAssertNil(model.importProgress)
        XCTAssertNil(model.importReport)
        XCTAssertNil(model.errorMessage)
        XCTAssertNil(model.notice)
        XCTAssertEqual(model.vaultAccounts.map(\.id), ids)
        XCTAssertEqual(try Data(contentsOf: rig.vaultURL), bytes)
    }

    func testImportWithoutStopAddsEveryFile() async throws {
        let rig = try makeModelRig()
        let model = try await rig.openedModel()
        let urls = try writeFiles(4)
        let before = model.vaultAccounts.count

        let result = await model.importFiles(urls)
        await model.settlePendingCommits()

        XCTAssertEqual(result, ImportResult(added: 4))
        XCTAssertEqual(model.vaultAccounts.count, before + 4)
    }

    func testStopWithoutARunningImportDoesNothing() async throws {
        let model = try await makeModelRig().openedModel()
        model.stopImport()
        XCTAssertNil(model.importProgress)
    }
}
