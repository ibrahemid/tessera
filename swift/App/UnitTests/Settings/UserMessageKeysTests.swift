import Foundation
import LocalAuthentication
import Security
import TesseraCore
import XCTest
@testable import Tessera

final class UserMessageKeysTests: XCTestCase {
    private static let errors: [any Error] = {
        let id = SEKeyID.random()
        var all: [any Error] = [
            SEKeyError.notAvailable, SEKeyError.noWrap, SEKeyError.keyItemMissing(id),
            SEKeyError.readBackMismatch(id), SEKeyError.verifyFailed, SEKeyError.deriveFailed,
            SEKeyError.malformedWrap,
            KeyItemError.missingEntitlement, KeyItemError.notFound, KeyItemError.duplicate,
            KeyItemError.interactionNotAllowed, KeyItemError.unexpected(errSecDecode, operation: "read"),
            MigrationError.legacyWrapChanged, MigrationError.wrapsChanged, MigrationError.restoreFailed,
            MigrationError.changedByAnotherApp,
            MigrationRollbackError.io(operation: "write", errno: ENOSPC),
            EnvelopeError.noWraps, EnvelopeError.tooManyWraps, EnvelopeError.appOnlyVault,
            EnvelopeError.invalidSecureEnclaveWrap, EnvelopeError.backupNeedsPassphrase,
            AppKey.AppKeyError.keychain(errSecDecode), AppKey.AppKeyError.missing,
        ]
        all += MigrationStep.allCases.map { MigrationError.verificationFailed($0) }
        return all
    }()

    func testEveryKeyErrorHasItsOwnText() {
        for error in Self.errors {
            for context in [UserMessage.Context.unlock, .settings] {
                let text = UserMessage.text(for: error, context: context)
                XCTAssertFalse(text.isEmpty, "\(error)")
                XCTAssertNotEqual(text, error.localizedDescription, "\(error)")
                XCTAssertEqual(UserMessage.textUnlessCancelled(for: error, context: context), text, "\(error)")
                assertFollowsCopyRules(text, "\(error)")
            }
        }
    }

    func testOwnerCheckReasonsFollowTheCopyRules() {
        for text in [UserMessage.changeRecoveryPassphraseReason, UserMessage.addRecoveryPassphraseReason,
                     UserMessage.resetReason, UserMessage.turnOnTouchIDReason,
                     UserMessage.turnOffTouchIDReason, UserMessage.recoveryPassphraseUnchanged, AppModel.unlockReason] {
            XCTAssertFalse(text.isEmpty)
            assertFollowsCopyRules(text, text)
        }
    }

    func testTextsThatSuggestARecoveryPassphraseSayWhatToDoWithoutOne() {
        for error in Self.errors {
            let text = UserMessage.text(for: error, context: .unlock)
            guard text.contains("with its recovery passphrase") else { continue }
            XCTAssertTrue(text.contains("Without one,") || text.contains(", or on the Mac that holds its key"),
                          "\(error): \(text)")
        }
        let missing = UserMessage.text(for: KeyItemError.notFound, context: .unlock)
        XCTAssertTrue(missing.hasSuffix("Without one, reset Tessera and restore an encrypted backup."))
    }

    func testAVaultWithoutAPassphraseSaysWhereItOpens() {
        let text = UserMessage.text(for: EnvelopeError.appOnlyVault, context: .unlock)
        XCTAssertEqual(text, "This vault has no passphrase. Open it on the Mac that holds its key.")
        XCTAssertFalse(text.contains("recovery passphrase"))
    }

    func testAFailedOwnerCheckLeavesTryAgainToTheButton() {
        let text = UserMessage.text(for: LAError(.authenticationFailed), context: .export)
        XCTAssertEqual(text, "Touch ID didn’t recognize that finger.")
        XCTAssertEqual(SheetButtons.secrets(.failed(text), close: {}, retry: {}).primary?.title, "Try Again")
    }

    func testCancelledKeychainAndOwnerChecksHaveNoText() {
        let cancels: [any Error] = [
            KeyItemError.unexpected(errSecUserCanceled, operation: "read"),
            AppKey.AppKeyError.keychain(errSecUserCanceled),
            LAError(.userCancel), LAError(.systemCancel), LAError(.appCancel),
        ]
        for error in cancels {
            XCTAssertTrue(UserMessage.isUserCancel(error), "\(error)")
            XCTAssertNil(UserMessage.textUnlessCancelled(for: error, context: .settings), "\(error)")
        }
        XCTAssertFalse(UserMessage.isUserCancel(KeyItemError.interactionNotAllowed))
    }

    func testResetLeftoversLeadWithTheOutcome() throws {
        XCTAssertNil(UserMessage.resetLeftovers(ResetLeftovers()))
        let kept = try XCTUnwrap(UserMessage.resetLeftovers(ResetLeftovers(keptCopies: [.backup], keptKeys: 1)))
        XCTAssertEqual(kept, "Tessera started over. Some files and keys of the old vault couldn’t be removed. "
                       + "Tessera tries again each time the vault opens.")
        let oneFile = try XCTUnwrap(UserMessage.resetLeftovers(ResetLeftovers(keptCopies: [.rollback])))
        XCTAssertEqual(oneFile, "Tessera started over. A file of the old vault couldn’t be removed. "
                       + "Tessera tries again each time the vault opens.")
        let deleted = try XCTUnwrap(UserMessage.resetLeftovers(ResetLeftovers(deletedCopies: [.backup, .rollback])))
        XCTAssertEqual(deleted, "Tessera started over. Some files of the old vault couldn’t go to the Trash, "
                       + "so Tessera deleted them.")
        let oneDeleted = try XCTUnwrap(UserMessage.resetLeftovers(ResetLeftovers(deletedCopies: [.backup])))
        XCTAssertTrue(oneDeleted.hasSuffix("A file of the old vault couldn’t go to the Trash, so Tessera deleted it."))
        let keys = try XCTUnwrap(UserMessage.resetLeftovers(ResetLeftovers(keptKeys: 2)))
        XCTAssertTrue(keys.contains("Some keys of the old vault couldn’t be removed."))
        let key = try XCTUnwrap(UserMessage.resetLeftovers(ResetLeftovers(keptKeys: 1)))
        XCTAssertTrue(key.contains("A key of the old vault couldn’t be removed."))
        for text in [kept, oneFile, deleted, oneDeleted, keys, key] {
            XCTAssertTrue(text.hasPrefix("Tessera started over."), text)
            assertFollowsCopyRules(text, text)
        }
    }

    func testRemovedWrapsBecomeOneNotice() throws {
        XCTAssertNil(UserMessage.removedWrapsNotice([]))

        let one = try XCTUnwrap(UserMessage.removedWrapsNotice([.secureEnclave]))
        XCTAssertEqual(one, "Another Mac’s key no longer opens this vault. "
                       + "Where it was used, unlock with the recovery passphrase.")

        let all = try XCTUnwrap(UserMessage.removedWrapsNotice([.unknown("hardware-key"), .passphrase,
                                                                .secureEnclave, .unknown("other")]))
        XCTAssertEqual(all, "Another Mac’s key, another passphrase and an unlock method from a newer Tessera "
                       + "no longer open this vault. Where they were used, unlock with the recovery passphrase.")
        XCTAssertFalse(all.contains("hardware-key"))
        assertFollowsCopyRules(one, one)
        assertFollowsCopyRules(all, all)
    }

    func testPendingKeyChangeCopyStatesWhatStillOpensTheVault() {
        XCTAssertEqual(UserMessage.pendingKeyChangeFinish,
                       "The old key can still open this vault until you enter the recovery passphrase.")
        XCTAssertEqual(UserMessage.pendingKeyChangeNeedsPassphrase,
                       "The old key can still open this vault until you set a recovery passphrase.")
    }

    private func assertFollowsCopyRules(_ text: String, _ message: String,
                                        file: StaticString = #filePath, line: UInt = #line) {
        for banned in ["...", "—", "!", "'"] {
            XCTAssertFalse(text.contains(banned), "\(banned) in \(message)", file: file, line: line)
        }
    }
}
