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
        for text in [UserMessage.changeRecoveryPassphraseReason, UserMessage.turnOnTouchIDReason,
                     UserMessage.turnOffTouchIDReason, UserMessage.recoveryPassphraseUnchanged, AppModel.unlockReason] {
            XCTAssertFalse(text.isEmpty)
            assertFollowsCopyRules(text, text)
        }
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

    func testRemovedWrapsBecomeOneNotice() throws {
        XCTAssertNil(UserMessage.removedWrapsNotice([]))

        let one = try XCTUnwrap(UserMessage.removedWrapsNotice([.secureEnclave]))
        XCTAssertTrue(one.contains("another Mac’s key"))
        XCTAssertFalse(one.contains(" and "))

        let all = try XCTUnwrap(UserMessage.removedWrapsNotice([.unknown("hardware-key"), .passphrase,
                                                                .secureEnclave, .unknown("other")]))
        XCTAssertTrue(all.contains("another Mac’s key, a second passphrase and a method from a newer Tessera"))
        XCTAssertFalse(all.contains("hardware-key"))
        assertFollowsCopyRules(one, one)
        assertFollowsCopyRules(all, all)
    }

    private func assertFollowsCopyRules(_ text: String, _ message: String,
                                        file: StaticString = #filePath, line: UInt = #line) {
        for banned in ["...", "—", "!", "'"] {
            XCTAssertFalse(text.contains(banned), "\(banned) in \(message)", file: file, line: line)
        }
    }
}
