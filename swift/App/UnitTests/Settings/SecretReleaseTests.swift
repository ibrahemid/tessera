import Foundation
import LocalAuthentication
import XCTest
import TesseraCore
@testable import Tessera

@MainActor
final class SecretReleaseTests: XCTestCase {
    private static let password = "backup-password-1"
    private let failedText = UserMessage.text(for: LAError(.authenticationFailed), context: .export)

    private func openedWithAccounts() async throws -> (ModelRig, AppModel) {
        let rig = try makeModelRig()
        let model = try await rig.openedModel()
        XCTAssertTrue(model.mutate {
            $0.append(contentsOf: [VaultFixture.account("a1", issuer: "GitHub", account: "me"),
                                   VaultFixture.account("a2", issuer: "Dropbox", account: "me")])
        })
        await model.settlePendingCommits()
        XCTAssertEqual(model.accounts.count, 2)
        return (rig, model)
    }

    private func asked(_ rig: ModelRig, since count: Int) -> [String] { Array(rig.authenticator.reasons.dropFirst(count)) }

    func testEachReasonCompletesTheSystemDialogSentence() {
        let reasons = SecretRelease.allCases.map(\.reason)
        XCTAssertEqual(Set(reasons).count, reasons.count)
        for reason in reasons {
            XCTAssertEqual(reason.first.map { $0.isLowercase }, true, reason)
            XCTAssertFalse(reason.hasSuffix("."), reason)
        }
    }

    // MARK: Cleartext exports

    func testCleartextExportFailsBeforeAnyPanelWhenTheOwnerCheckFails() async throws {
        let (rig, model) = try await openedWithAccounts()
        let before = rig.authenticator.reasons.count
        rig.authenticator.fail(with: .authenticationFailed)
        let result = await model.exportAccounts(.aegis, scope: .all, selectedIDs: [])
        XCTAssertEqual(result, .failed(failedText))
        XCTAssertEqual(asked(rig, since: before), [SecretRelease.exportAccounts.reason])
    }

    func testCleartextExportStopsBeforeAnyPanelWhenTheOwnerCancels() async throws {
        let (rig, model) = try await openedWithAccounts()
        let before = rig.authenticator.reasons.count
        rig.authenticator.fail(with: .userCancel)
        for format in ExportFormat.allCases {
            let result = await model.exportAccounts(format, scope: .all, selectedIDs: [])
            XCTAssertEqual(result, .cancelled, "\(format)")
        }
        XCTAssertEqual(asked(rig, since: before), ExportFormat.allCases.map { _ in SecretRelease.exportAccounts.reason })
    }

    func testPlainTextExportFailsBeforeAnyPanelWhenTheOwnerCheckFails() async throws {
        let (rig, model) = try await openedWithAccounts()
        let before = rig.authenticator.reasons.count
        rig.authenticator.fail(with: .authenticationFailed)
        let notice = await model.exportPlaintextLinks()
        XCTAssertEqual(notice, .failure(failedText))
        XCTAssertEqual(asked(rig, since: before), [SecretRelease.plainTextExport.reason])
    }

    func testPlainTextExportShowsNothingWhenTheOwnerCancels() async throws {
        let (rig, model) = try await openedWithAccounts()
        let before = rig.authenticator.reasons.count
        rig.authenticator.fail(with: .userCancel)
        let notice = await model.exportPlaintextLinks()
        XCTAssertNil(notice)
        XCTAssertNil(model.notice)
        XCTAssertEqual(asked(rig, since: before), [SecretRelease.plainTextExport.reason])
    }

    // MARK: Encrypted export

    func testEncryptedExportWritesNothingWhenTheOwnerCheckFails() async throws {
        let (rig, model) = try await openedWithAccounts()
        let url = try makeScratchDirectory().appendingPathComponent("tessera-backup.json")
        let before = rig.authenticator.reasons.count
        rig.authenticator.fail(with: .authenticationFailed)
        let outcome = await model.exportBackup(to: url, password: Self.password)
        XCTAssertEqual(outcome, .failed(failedText))
        XCTAssertFalse(FileManager.default.fileExists(atPath: url.path))
        XCTAssertNil(model.lastBackupExport)
        XCTAssertEqual(asked(rig, since: before), [SecretRelease.encryptedExport.reason])
    }

    func testEncryptedExportWritesNothingWhenTheOwnerCancels() async throws {
        let (rig, model) = try await openedWithAccounts()
        let url = try makeScratchDirectory().appendingPathComponent("tessera-backup.json")
        rig.authenticator.fail(with: .userCancel)
        let outcome = await model.exportBackup(to: url, password: Self.password)
        XCTAssertEqual(outcome, .cancelled)
        XCTAssertFalse(FileManager.default.fileExists(atPath: url.path))
    }

    func testEncryptedExportWritesOnceTheOwnerConfirms() async throws {
        let (rig, model) = try await openedWithAccounts()
        let url = try makeScratchDirectory().appendingPathComponent("tessera-backup.json")
        let before = rig.authenticator.reasons.count
        let outcome = await model.exportBackup(to: url, password: Self.password)
        XCTAssertEqual(outcome, .saved(url))
        XCTAssertEqual(asked(rig, since: before), [SecretRelease.encryptedExport.reason])
        let exported = try Envelope.decode(Data(contentsOf: url)).open(passphrase: Self.password, argon2: TestArgon2())
        XCTAssertEqual(Set(exported.map(\.id)), ["a1", "a2"])
    }

    func testATooShortPasswordFailsWithoutAskingTheOwner() async throws {
        let (rig, model) = try await openedWithAccounts()
        let url = try makeScratchDirectory().appendingPathComponent("tessera-backup.json")
        let before = rig.authenticator.reasons.count
        _ = await model.exportBackup(to: url, password: "short")
        XCTAssertEqual(asked(rig, since: before), [])
    }

    func testALockDuringTheOwnerCheckCancelsTheExport() async throws {
        let (rig, model) = try await openedWithAccounts()
        let url = try makeScratchDirectory().appendingPathComponent("tessera-backup.json")
        rig.hold.hold(.ownerCheck)
        let export = Task { await model.exportBackup(to: url, password: Self.password) }
        await waitUntil { rig.hold.waiting(.ownerCheck) == 1 }
        model.lock(reason: .screenLocked)
        rig.hold.release(.ownerCheck)
        let outcome = await export.value
        XCTAssertEqual(outcome, .cancelled)
        XCTAssertFalse(FileManager.default.fileExists(atPath: url.path))
    }

    func testALockedVaultNeverAsksTheOwner() async throws {
        let (rig, model) = try await openedWithAccounts()
        model.lock()
        let before = rig.authenticator.reasons.count
        for release in SecretRelease.allCases {
            let check = await model.confirmOwner(to: release)
            XCTAssertEqual(check, .cancelled)
        }
        XCTAssertEqual(asked(rig, since: before), [])
    }

    // MARK: Sheets that show secrets

    func testTheSheetShowsSecretsOnlyOnceTheOwnerConfirms() async throws {
        let (rig, model) = try await openedWithAccounts()
        let before = rig.authenticator.reasons.count
        for release in [SecretRelease.setupKey, .transferCodes] {
            let gate = SecretGate(release)
            rig.hold.hold(.ownerCheck)
            let opening = Task { await gate.open(with: model) }
            await waitUntil { rig.hold.waiting(.ownerCheck) == 1 }
            XCTAssertEqual(gate.state, .checking)
            XCTAssertFalse(gate.isOpen)
            rig.hold.release(.ownerCheck)
            let stays = await opening.value
            XCTAssertTrue(stays)
            XCTAssertTrue(gate.isOpen)
            let again = await gate.open(with: model)
            XCTAssertTrue(again)
        }
        XCTAssertEqual(asked(rig, since: before), [SecretRelease.setupKey.reason, SecretRelease.transferCodes.reason])
    }

    func testAFailedCheckKeepsTheSecretsHiddenAndSaysWhy() async throws {
        let (rig, model) = try await openedWithAccounts()
        rig.authenticator.fail(with: .authenticationFailed)
        let gate = SecretGate(.transferCodes)
        let stays = await gate.open(with: model)
        XCTAssertTrue(stays)
        XCTAssertEqual(gate.state, .failed(failedText))
        XCTAssertFalse(gate.isOpen)
    }

    func testACancelledCheckClosesTheSheet() async throws {
        let (rig, model) = try await openedWithAccounts()
        rig.authenticator.fail(with: .userCancel)
        let gate = SecretGate(.setupKey)
        let stays = await gate.open(with: model)
        XCTAssertFalse(stays)
        XCTAssertFalse(gate.isOpen)
        XCTAssertNil(model.notice)
    }

    func testALockDuringTheCheckClosesTheSheet() async throws {
        let (rig, model) = try await openedWithAccounts()
        rig.hold.hold(.ownerCheck)
        let gate = SecretGate(.setupKey)
        let opening = Task { await gate.open(with: model) }
        await waitUntil { rig.hold.waiting(.ownerCheck) == 1 }
        model.lock()
        rig.hold.release(.ownerCheck)
        let stays = await opening.value
        XCTAssertFalse(stays)
        XCTAssertFalse(gate.isOpen)
    }
}
