import XCTest
import TesseraCore
@testable import Tessera

final class NoteEditTests: XCTestCase {
    func testLineBreaksBecomeLineFeeds() {
        XCTAssertEqual(NoteEdit.cleaned("one\r\ntwo\rthree\nfour"), "one\ntwo\nthree\nfour")
        XCTAssertEqual(NoteEdit.cleaned("one\r\r\ntwo"), "one\n\ntwo")
    }

    func testControlAndDirectionCharactersAreRemoved() {
        XCTAssertEqual(NoteEdit.cleaned("a\u{0}b\u{7F}c\u{85}d\u{202E}e\u{2066}f\u{FEFF}g"), "abcdefg")
        XCTAssertEqual(NoteEdit.cleaned("key:\tvalue\u{1B}[0m"), "key:\tvalue[0m")
    }

    func testOuterWhitespaceIsTrimmed() {
        XCTAssertEqual(NoteEdit.cleaned("\r\n  codes in the safe \n\t"), "codes in the safe")
        XCTAssertEqual(NoteEdit.cleaned(" \r\n\t\u{0} "), "")
    }

    func testSearchIgnoresNotes() {
        var a = VaultFixture.account("1", issuer: "GitHub", account: "me")
        a.note = "recovery codes in the safe"
        XCTAssertFalse(VaultList.matches(a, query: "safe"))
        XCTAssertTrue(VaultList.matches(a, query: "git"))
        XCTAssertEqual(VaultList.visible([a], scope: .all, query: "recovery"), [])
    }
}

@MainActor
final class NoteEditModelTests: XCTestCase {
    private func model(with account: Account) async throws -> (AppModel, ModelRig) {
        let rig = try makeModelRig()
        let model = try await rig.openedModel()
        try model.stage { $0 = [account] }
        await model.settlePendingCommits()
        return (model, rig)
    }

    private func github(note: String = "") -> Account {
        var a = VaultFixture.account("1", issuer: "GitHub", account: "me", updatedAt: 1)
        a.note = note
        return a
    }

    private func save(_ note: String, on account: Account, in model: AppModel) async -> String? {
        let reason = model.applyDetails(account, tags: account.tags, note: note,
                                        parameters: ParameterDraft(account))
        await model.settlePendingCommits()
        return reason
    }

    func testSavingStoresTheCleanedNoteAndStampsTheEdit() async throws {
        let (model, rig) = try await model(with: github())
        let before = Int64(Date().timeIntervalSince1970)
        let reason = await save("  codes\r\nin the safe\u{202E} \r", on: github(), in: model)
        XCTAssertNil(reason)
        XCTAssertEqual(model.accounts.first?.note, "codes\nin the safe")
        XCTAssertGreaterThanOrEqual(model.accounts.first?.updatedAt ?? 0, before)
        let reopened = try await rig.openedModel()
        XCTAssertEqual(reopened.accounts.first?.note, "codes\nin the safe")
    }

    func testAnEmptyNoteClearsIt() async throws {
        let (model, rig) = try await model(with: github(note: "old"))
        let reason = await save(" \r\n\t ", on: github(note: "old"), in: model)
        XCTAssertNil(reason)
        XCTAssertEqual(model.accounts.first?.note, "")
        let reopened = try await rig.openedModel()
        XCTAssertEqual(reopened.accounts.first?.note, "")
    }

    func testAnUnchangedNoteWritesNothing() async throws {
        let (model, rig) = try await model(with: github(note: "codes\nin the safe"))
        let bytes = try rig.fileBytes()
        let reason = await save(" codes\r\nin the safe ", on: github(note: "codes\nin the safe"), in: model)
        XCTAssertNil(reason)
        XCTAssertEqual(model.accounts.first?.updatedAt, 1)
        XCTAssertEqual(try rig.fileBytes(), bytes)
    }
}
