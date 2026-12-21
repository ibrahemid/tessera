import SwiftUI
import XCTest
import TesseraCore
@testable import Tessera

@MainActor
final class SheetButtonsTests: XCTestCase {
    private typealias Placement = SheetButtons.Placement

    private func titles(_ buttons: SheetButtons) -> [String] { buttons.placements.map(\.title) }

    func testCancelIsBorderedOnEscapeAndTheDefaultIsProminentOnReturn() {
        let buttons = SheetButtons(cancel: SheetAction(title: "Cancel") {}, primary: SheetAction(title: "Save") {})
        XCTAssertEqual(buttons.placements, [
            Placement(title: "Cancel", prominent: false, shortcut: .cancel, enabled: true),
            Placement(title: "Save", prominent: true, shortcut: .defaultAction, enabled: true),
        ])
    }

    func testADisabledDefaultKeepsItsPlace() {
        let buttons = SheetButtons(cancel: SheetAction(title: "Cancel") {},
                                   primary: SheetAction(title: "Add", enabled: false) {})
        XCTAssertEqual(buttons.primaryPlacement,
                       Placement(title: "Add", prominent: true, shortcut: .defaultAction, enabled: false))
    }

    func testAPrimaryThatIsNotTheDefaultLeavesReturnFree() {
        let buttons = SheetButtons(cancel: SheetAction(title: "Cancel") {}, primary: SheetAction(title: "Save") {},
                                   primaryIsDefault: false)
        XCTAssertEqual(buttons.primaryPlacement?.shortcut, nil)
        XCTAssertEqual(buttons.primaryPlacement?.prominent, true)
    }

    func testDoneAloneIsProminentAndTheDefault() {
        XCTAssertEqual(SheetButtons.done {}.placements,
                       [Placement(title: "Done", prominent: true, shortcut: .defaultAction, enabled: true)])
    }

    func testRetryPairsDoneWithTryAgain() {
        XCTAssertEqual(SheetButtons.retry({}, close: {}).placements, [
            Placement(title: "Done", prominent: false, shortcut: .cancel, enabled: true),
            Placement(title: "Try Again", prominent: true, shortcut: .defaultAction, enabled: true),
        ])
    }

    func testCancelAloneHasNoDefault() {
        XCTAssertEqual(SheetButtons.cancel {}.placements,
                       [Placement(title: "Cancel", prominent: false, shortcut: .cancel, enabled: true)])
    }

    func testTheOwnerCheckFooterFollowsTheCheck() {
        XCTAssertEqual(titles(.secrets(.checking, close: {}, retry: {})), ["Cancel"])
        XCTAssertEqual(titles(.secrets(.failed("Not confirmed."), close: {}, retry: {})), ["Done", "Try Again"])
        XCTAssertEqual(SheetButtons.secrets(.open, close: {}, retry: {}).placements,
                       [Placement(title: "Done", prominent: true, shortcut: .defaultAction, enabled: true)])
    }
}

@MainActor
final class AddAccountSheetTests: XCTestCase {
    private let add = SheetAction(title: "Add") {}

    private func titles(added: Int, inputEdited: Bool) -> [String] {
        AddAccountView.footer(added: added, inputEdited: inputEdited, primary: add) {}.placements.map(\.title)
    }

    func testBeforeAnythingIsAddedTheSheetOffersCancelAndAdd() {
        XCTAssertEqual(titles(added: 0, inputEdited: false), ["Cancel", "Add"])
        XCTAssertEqual(titles(added: 0, inputEdited: true), ["Cancel", "Add"])
    }

    func testOnceAccountsAreAddedDoneIsTheOnlyButton() {
        let buttons = AddAccountView.footer(added: 2, inputEdited: false, primary: add) {}
        XCTAssertEqual(buttons.placements,
                       [SheetButtons.Placement(title: "Done", prominent: true, shortcut: .defaultAction, enabled: true)])
    }

    func testEditingTheTextAfterAnImportOffersAddBesideDone() {
        let buttons = AddAccountView.footer(added: 2, inputEdited: true, primary: add) {}
        XCTAssertEqual(buttons.placements.map(\.title), ["Done", "Add"])
        XCTAssertEqual(buttons.primaryPlacement?.shortcut, .defaultAction)
    }

    func testTheTitleNamesOneAccountInTheManualForm() {
        XCTAssertEqual(AddAccountView.title(manual: true), "Add Account")
        XCTAssertEqual(AddAccountView.title(manual: false), "Add Accounts")
    }

    func testTheReportSaysWhatWasAddedInWords() {
        let noQR = ImportItemFailure(source: "screenshot.png", reason: "No QR code found.", kind: .noQR)
        let item = ImportItemFailure(source: "Line 2", reason: "Not a setup link.")
        XCTAssertEqual(ImportSummary(added: 3, duplicates: 1, failures: []).addedText,
                       "Added 3 accounts and skipped 1 duplicate")
        XCTAssertEqual(ImportSummary(added: 1, duplicates: 0, failures: [noQR]).addedText, "Added 1 account")
        XCTAssertEqual(ImportSummary(added: 0, duplicates: 2, failures: []).addedText, "Skipped 2 duplicates")
        XCTAssertNil(ImportSummary(added: 0, duplicates: 0, failures: [item]).addedText)
        XCTAssertEqual(ImportSummary(added: 1, duplicates: 0, failures: [noQR, item, item]).problemText,
                       "1 image had no QR code and 2 items couldn’t be imported")
        XCTAssertNil(ImportSummary(added: 1, duplicates: 0, failures: []).problemText)
    }

    func testTheReportNotesAShortenedList() {
        var problems = ImportProblems()
        for line in 0...InputDetect.maxItemErrors {
            problems.add(ImportItemFailure(source: "Line \(line)", reason: "Not a setup link."))
        }
        XCTAssertEqual(ImportSummary(added: 0, duplicates: 0, problems: problems).listNote,
                       "Showing the first \(InputDetect.maxItemErrors).")
        XCTAssertNil(ImportSummary(added: 0, duplicates: 0, failures: []).listNote)
    }
}

@MainActor
final class ManualEntryModelTests: XCTestCase {
    func testTheManualFormAddsASteamAccount() async throws {
        let model = try await makeModelRig().openedModel()
        var entry = ManualEntry(issuer: "Steam", account: "me", secret: "JBSWY3DPEHPK3PXP")
        entry.parameters.setType(.steam)
        XCTAssertTrue(entry.canAdd)
        XCTAssertTrue(entry.add(to: model))
        await model.settlePendingCommits()
        let added = try XCTUnwrap(model.vaultAccounts.first { $0.issuer == "Steam" })
        XCTAssertEqual(added.type, .steam)
        XCTAssertEqual(added.digits, 5)
    }

    func testTheManualFormNeedsAKeyAndAName() {
        XCTAssertFalse(ManualEntry(issuer: "GitHub").canAdd)
        XCTAssertFalse(ManualEntry(secret: "JBSWY3DPEHPK3PXP").canAdd)
        XCTAssertTrue(ManualEntry(account: "me", secret: "JBSWY3DPEHPK3PXP").canAdd)
    }
}

@MainActor
final class CodeParameterTests: XCTestCase {
    func testEveryTypeIsOffered() {
        XCTAssertEqual(ParameterDraft.types, [.totp, .hotp, .steam])
        XCTAssertEqual(ParameterDraft.types.map(CodeParameterGrid.title(for:)),
                       ["Time-based (TOTP)", "Counter (HOTP)", "Steam"])
        XCTAssertEqual(CodeParameterGrid.title(for: .unrecognized("push")), RowSpeech.unavailable)
    }

    func testANewDraftIsAStandardTimeBasedCode() {
        let draft = ParameterDraft()
        XCTAssertEqual(draft.type, .totp)
        XCTAssertEqual(draft.algorithm, "SHA1")
        XCTAssertEqual(draft.digits, 6)
        XCTAssertEqual(draft.period, 30)
        XCTAssertEqual(draft.counter, 0)
    }

    func testTheSummaryNamesOnlyWhatTheTypeUses() {
        var draft = ParameterDraft()
        XCTAssertEqual(draft.summary, "TOTP · SHA1 · 6 digits · 30s")
        draft.setType(.steam)
        XCTAssertEqual(draft.digits, 5)
        XCTAssertEqual(draft.summary, "Steam · 30s")
        draft.setType(.hotp)
        XCTAssertEqual(draft.summary, "HOTP · SHA1 · 6 digits · counter 0")
    }

    func testTheInvalidKeyMessageUsesTheSetupWords() {
        XCTAssertEqual(ParameterEditError.invalidSecret.text, "Paste a setup key or a setup link.")
    }
}

@MainActor
final class EditAccountSheetTests: XCTestCase {
    func testAVaultWithAnUnknownTypeShowsReadOnlyDetails() {
        XCTAssertEqual(EditAccountView.title(isReadOnly: true), "Account Details")
        XCTAssertEqual(EditAccountView.title(isReadOnly: false), "Edit Account")
        let readOnly = EditAccountView.footer(isReadOnly: true, canSave: true, noteFocused: false, close: {}, save: {})
        XCTAssertEqual(readOnly.placements,
                       [SheetButtons.Placement(title: "Done", prominent: true, shortcut: .defaultAction, enabled: true)])
    }

    func testSaveStopsBeingTheDefaultWhileTheNoteIsFocused() {
        let editing = EditAccountView.footer(isReadOnly: false, canSave: false, noteFocused: false, close: {}, save: {})
        XCTAssertEqual(editing.placements.map(\.title), ["Cancel", "Save"])
        XCTAssertEqual(editing.primaryPlacement?.enabled, false)
        XCTAssertEqual(editing.primaryPlacement?.shortcut, .defaultAction)
        let inNote = EditAccountView.footer(isReadOnly: false, canSave: true, noteFocused: true, close: {}, save: {})
        XCTAssertNil(inNote.primaryPlacement?.shortcut)
    }

    func testTheFieldsScrollBeforeTheFooterLeavesTheScreen() {
        XCTAssertEqual(EditAccountView.fieldsCap(screenHeight: 1_000), 460)
        XCTAssertEqual(EditAccountView.fieldsCap(screenHeight: 600), 280)
        XCTAssertEqual(EditAccountView.fieldsCap(screenHeight: 400), 200)
    }
}

@MainActor
final class MergeSheetTests: XCTestCase {
    func testAMergeThatStoppedPartwayOffersMergeAgain() {
        let partial = MergeVaultView.reportFooter(canRetry: true, close: {}, retry: {})
        XCTAssertEqual(partial.placements, [
            SheetButtons.Placement(title: "Done", prominent: false, shortcut: .cancel, enabled: true),
            SheetButtons.Placement(title: "Merge Again", prominent: true, shortcut: .defaultAction, enabled: true),
        ])
        XCTAssertEqual(MergeVaultView.reportFooter(canRetry: false, close: {}, retry: {}).placements.map(\.title),
                       ["Done"])
    }

    func testTheReportCountsSkippedDuplicates() {
        XCTAssertEqual(MergeVaultView.phrase(MergeSideReport(added: 2, duplicate: 1)), "2 added, 1 duplicate skipped")
        XCTAssertEqual(MergeVaultView.phrase(MergeSideReport(trashed: 1, duplicate: 3)),
                       "1 moved to the Trash, 3 duplicates skipped")
    }

    func testTheFormatWarningNamesTheVersionsThatCannotOpenIt() {
        XCTAssertTrue(MergeVaultView.formatWarning.contains("vault format 2"))
        XCTAssertTrue(MergeVaultView.formatWarning.contains("before 1.2.0"))
    }

    func testThePassphraseToggleIsNamedForItsAction() {
        XCTAssertEqual(PassphraseField.toggleTitle(for: "Passphrase", shown: false), "Show Passphrase")
        XCTAssertEqual(PassphraseField.toggleTitle(for: "Passphrase", shown: true), "Hide Passphrase")
    }
}

@MainActor
final class TransferSheetTests: XCTestCase {
    func testPreviousAndNextUseCommandBrackets() {
        XCTAssertEqual(TransferQRView.previousShortcut.key.character, "[")
        XCTAssertEqual(TransferQRView.previousShortcut.modifiers, .command)
        XCTAssertEqual(TransferQRView.nextShortcut.key.character, "]")
        XCTAssertEqual(TransferQRView.nextShortcut.modifiers, .command)
    }

    func testTheNamesListStopsAtAWholeRow() {
        XCTAssertEqual(WholeRowScroll<EmptyView>.height(rows: [20, 20, 20], spacing: 3, maxHeight: 50), 43)
        XCTAssertEqual(WholeRowScroll<EmptyView>.height(rows: [20, 20], spacing: 3, maxHeight: 96), 43)
        XCTAssertEqual(WholeRowScroll<EmptyView>.height(rows: [60], spacing: 3, maxHeight: 50), 50)
        XCTAssertEqual(WholeRowScroll<EmptyView>.height(rows: [20, nil], spacing: 3, maxHeight: 50), 50)
        XCTAssertEqual(WholeRowScroll<EmptyView>.height(rows: [], spacing: 3, maxHeight: 50), 0)
    }
}
