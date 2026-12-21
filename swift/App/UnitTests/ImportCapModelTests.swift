import XCTest
import TesseraCore
@testable import Tessera

@MainActor
final class ImportCapModelTests: XCTestCase {
    private static let link = "otpauth://totp/Dropbox:me?secret=GEZDGNBVGY3TQOJQGEZDGNBVGY3TQOJQ&issuer=Dropbox"

    private func setupKeys(_ count: Int) -> String {
        String(repeating: "JBSWY3DPEHPK3PXP\n", count: count)
    }

    private func vaultState(_ rig: ModelRig, _ model: AppModel) throws -> (ids: [String], bytes: Data) {
        (model.vaultAccounts.map(\.id), try Data(contentsOf: rig.vaultURL))
    }

    func testPasteOverTheCapChangesNothing() async throws {
        let rig = try makeModelRig()
        let model = try await rig.openedModel()
        let before = try vaultState(rig, model)

        let added = await model.importReporting(setupKeys(Account.maxPerInput + 1))
        XCTAssertFalse(added)
        await model.settlePendingCommits()

        let after = try vaultState(rig, model)
        XCTAssertEqual(after.ids, before.ids)
        XCTAssertEqual(after.bytes, before.bytes)
        let report = try XCTUnwrap(model.importReport)
        XCTAssertEqual(report.failures.map(\.reason), [UserMessage.tooManyAccounts])
        XCTAssertEqual(report.line, "1 item couldn’t be imported")
    }

    func testFilesOverTheCapTogetherChangeNothing() async throws {
        let rig = try makeModelRig()
        let model = try await rig.openedModel()
        let dir = try makeTemporaryDirectory("import-cap")
        let half = Account.maxPerInput / 2 + 1
        let first = dir.appendingPathComponent("first.txt")
        let second = dir.appendingPathComponent("second.txt")
        try Data((Self.link + "\n" + setupKeys(half)).utf8).write(to: first)
        try Data(setupKeys(half).utf8).write(to: second)
        let before = try vaultState(rig, model)

        let result = await model.importFiles([first, second])
        await model.settlePendingCommits()

        XCTAssertEqual(result.added, 0)
        XCTAssertNil(result.backup)
        let after = try vaultState(rig, model)
        XCTAssertEqual(after.ids, before.ids)
        XCTAssertEqual(after.bytes, before.bytes)
        let report = try XCTUnwrap(model.importReport)
        XCTAssertEqual(report.failures.map(\.source), ["second.txt"])
        XCTAssertEqual(report.failures.map(\.reason), [UserMessage.tooManyAccounts])
        XCTAssertTrue(report.needsReview)
    }

    func testPastedProblemsPastTheFirstHundredAreCounted() async throws {
        let model = try await makeModelRig().openedModel()
        let text = ([Self.link] + Array(repeating: "not a code", count: 150)).joined(separator: "\n")

        let added = await model.importReporting(text)
        XCTAssertTrue(added)
        await model.settlePendingCommits()

        let report = try XCTUnwrap(model.importReport)
        XCTAssertEqual(report.failures.count, InputDetect.maxItemErrors)
        XCTAssertEqual(report.failures.last?.source, "Line 101")
        XCTAssertEqual(report.line, "Added Dropbox (me). 150 items couldn’t be imported.")
        XCTAssertEqual(report.listNote, "Showing the first 100.")
    }
}
