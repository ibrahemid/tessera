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

    func testCleartextExportRendersTheSecretsOnlyOnceTheOwnerConfirms() async throws {
        let (rig, model) = try await openedWithAccounts()
        let before = rig.authenticator.reasons.count
        var rendersAfterAsking: [Int] = []
        rig.authenticator.fail(with: .userCancel)
        let cancelled = await model.exportAccounts(.aegis, scope: .all, selectedIDs: []) { format, accounts in
            rendersAfterAsking.append(self.asked(rig, since: before).count)
            return try model.prepareExport(format, accounts: accounts)
        }
        XCTAssertEqual(cancelled, .cancelled)
        XCTAssertEqual(rendersAfterAsking, [])
        rig.authenticator.fail(with: nil)
        let failed = await model.exportAccounts(.aegis, scope: .all, selectedIDs: []) { _, _ in
            rendersAfterAsking.append(self.asked(rig, since: before).count)
            throw ExportError.nothingToExport
        }
        XCTAssertEqual(failed, .failed(UserMessage.text(for: ExportError.nothingToExport, context: .export)))
        XCTAssertEqual(rendersAfterAsking, [2])
    }

    func testPlainTextExportFailsBeforeAnyPanelWhenTheOwnerCheckFails() async throws {
        let (rig, model) = try await openedWithAccounts()
        let before = rig.authenticator.reasons.count
        rig.authenticator.fail(with: .authenticationFailed)
        let report = await model.exportPlaintextLinks()
        XCTAssertEqual(report, LinkExportReport(notice: .failure(failedText)))
        XCTAssertEqual(asked(rig, since: before), [SecretRelease.plainTextExport.reason])
    }

    func testPlainTextExportShowsNothingWhenTheOwnerCancels() async throws {
        let (rig, model) = try await openedWithAccounts()
        let before = rig.authenticator.reasons.count
        rig.authenticator.fail(with: .userCancel)
        let report = await model.exportPlaintextLinks()
        XCTAssertNil(report)
        XCTAssertNil(model.notice)
        XCTAssertEqual(asked(rig, since: before), [SecretRelease.plainTextExport.reason])
    }

    func testPlainTextExportWritesOnceTheOwnerConfirms() async throws {
        let (rig, model) = try await openedWithAccounts()
        let url = try makeScratchDirectory().appendingPathComponent("tessera-accounts.txt")
        let before = rig.authenticator.reasons.count
        let report = await model.exportPlaintextLinks { url }
        XCTAssertEqual(report, LinkExportReport(notice: .info("Exported 2 links to tessera-accounts.txt")))
        XCTAssertTrue(FileManager.default.fileExists(atPath: url.path))
        XCTAssertEqual(asked(rig, since: before), [SecretRelease.plainTextExport.reason])
    }

    func testALockWhileThePlainTextPanelIsUpWritesNothing() async throws {
        let (_, model) = try await openedWithAccounts()
        let url = try makeScratchDirectory().appendingPathComponent("tessera-accounts.txt")
        let report = await model.exportPlaintextLinks {
            model.lock(reason: .screenLocked)
            return url
        }
        XCTAssertNil(report)
        XCTAssertTrue(model.isLocked)
        XCTAssertFalse(FileManager.default.fileExists(atPath: url.path))
    }

    func testALockAndUnlockWhileThePlainTextPanelIsUpWritesNothing() async throws {
        let (_, model) = try await openedWithAccounts()
        let url = try makeScratchDirectory().appendingPathComponent("tessera-accounts.txt")
        let report = await model.exportPlaintextLinks {
            model.lock(reason: .screenLocked)
            await model.open()
            return url
        }
        XCTAssertNil(report)
        XCTAssertFalse(model.isLocked)
        XCTAssertFalse(FileManager.default.fileExists(atPath: url.path))
    }

    // MARK: QR image

    private func qrImage() throws -> NSImage {
        try XCTUnwrap(QRImage.generate(from: "otpauth://totp/x?secret=JBSWY3DPEHPK3PXP"))
    }

    func testSaveQRImageWritesThePNG() async throws {
        let (_, model) = try await openedWithAccounts()
        let url = try makeScratchDirectory().appendingPathComponent("GitHub.png")
        let problem = await model.saveQRImage(try qrImage(), for: model.accounts[0]) { url }
        XCTAssertNil(problem)
        let bytes = try Data(contentsOf: url)
        XCTAssertEqual(Array(bytes.prefix(4)), [0x89, 0x50, 0x4E, 0x47])
    }

    func testALockWhileTheQRSavePanelIsUpWritesNothing() async throws {
        let (_, model) = try await openedWithAccounts()
        let url = try makeScratchDirectory().appendingPathComponent("GitHub.png")
        let problem = await model.saveQRImage(try qrImage(), for: model.accounts[0]) {
            model.lock(reason: .screenLocked)
            return url
        }
        XCTAssertNil(problem)
        XCTAssertTrue(model.isLocked)
        XCTAssertFalse(FileManager.default.fileExists(atPath: url.path))
    }

    func testALockAndUnlockWhileTheQRSavePanelIsUpWritesNothing() async throws {
        let (_, model) = try await openedWithAccounts()
        let url = try makeScratchDirectory().appendingPathComponent("GitHub.png")
        let problem = await model.saveQRImage(try qrImage(), for: model.accounts[0]) {
            model.lock(reason: .screenLocked)
            await model.open()
            return url
        }
        XCTAssertNil(problem)
        XCTAssertFalse(model.isLocked)
        XCTAssertFalse(FileManager.default.fileExists(atPath: url.path))
    }

    // MARK: Unknown types

    private let leftOut = ExportSkip(label: "Okta (you)", reason: UserMessage.unknownTypeLeftOut)

    func testPlainTextExportNamesTheAccountsItLeavesOut() async throws {
        let (_, model) = try await openedWithAccounts()
        model.vaultAccounts.append(UnknownTypeFixture.unknown)
        let url = try makeScratchDirectory().appendingPathComponent("tessera-accounts.txt")
        let report = await model.exportPlaintextLinks { url }
        XCTAssertEqual(report, LinkExportReport(notice: .info("Exported 2 links to tessera-accounts.txt"), skipped: [leftOut]))
        let text = try String(contentsOf: url, encoding: .utf8)
        XCTAssertEqual(text.split(separator: "\n").count, 2)
        XCTAssertFalse(text.contains("Okta"))
    }

    func testPlainTextExportOfOnlyUnknownTypesAsksNobodyAndWritesNothing() async throws {
        let (rig, model) = try await openedWithAccounts()
        model.vaultAccounts = [UnknownTypeFixture.unknown]
        let before = rig.authenticator.reasons.count
        var panels = 0
        let report = await model.exportPlaintextLinks {
            panels += 1
            return nil
        }
        XCTAssertEqual(report, LinkExportReport(notice: .failure("Exported no accounts."), skipped: [leftOut]))
        XCTAssertEqual(panels, 0)
        XCTAssertEqual(asked(rig, since: before), [])
    }

    func testEncryptedExportOfAVaultWithAnUnknownTypeSaysToUpdateTessera() async throws {
        let (rig, model) = try await openedWithAccounts()
        let url = try makeScratchDirectory().appendingPathComponent("tessera-backup.json")
        for unknown in [UnknownTypeFixture.unknown, TrashFixture.trashed(UnknownTypeFixture.unknown, at: 5)] {
            model.vaultAccounts.append(unknown)
            let before = rig.authenticator.reasons.count
            XCTAssertEqual(model.backupExportProblem, UserMessage.unknownTypeBlocksBackupExport)
            let outcome = await model.exportBackup(to: url, password: Self.password)
            XCTAssertEqual(outcome, .failed(UserMessage.unknownTypeBlocksBackupExport))
            XCTAssertTrue(UserMessage.unknownTypeBlocksBackupExport.hasSuffix("Update Tessera to export a backup."))
            XCTAssertEqual(asked(rig, since: before), [])
            XCTAssertFalse(FileManager.default.fileExists(atPath: url.path))
            model.vaultAccounts.removeLast()
        }
        XCTAssertNil(model.backupExportProblem)
    }

    func testASetupKeyOfAnUnknownTypeIsNeverCopied() async {
        let model = AppModel(demo: .populated)
        let pasteboard = DiscardingPasteboard()
        await model.copySetupSecret(.key, of: UnknownTypeFixture.unknown, to: pasteboard)
        XCTAssertEqual(model.notice, .failure(UserMessage.unknownTypeLeftOut))
        XCTAssertEqual(pasteboard.changeCount, 0)
        XCTAssertNil(model.secretBase32(for: UnknownTypeFixture.unknown))
        XCTAssertNotNil(model.secretBase32(for: UnknownTypeFixture.github))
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

    func testASecondOpenWhileTheCheckRunsAsksNoOneAgain() async throws {
        let (rig, model) = try await openedWithAccounts()
        let before = rig.authenticator.reasons.count
        let gate = SecretGate(.setupKey)
        rig.hold.hold(.ownerCheck)
        let first = Task { await gate.open(with: model) }
        await waitUntil { rig.hold.waiting(.ownerCheck) == 1 }
        let secondDone = CallCounter()
        let second = Task {
            let stays = await gate.open(with: model)
            secondDone.increment()
            return stays
        }
        await waitUntil { secondDone.value == 1 || rig.hold.waiting(.ownerCheck) == 2 }
        rig.hold.release(.ownerCheck)
        let secondStays = await second.value
        let firstStays = await first.value
        XCTAssertTrue(firstStays)
        XCTAssertTrue(secondStays)
        XCTAssertEqual(gate.state, .open)
        XCTAssertEqual(asked(rig, since: before), [SecretRelease.setupKey.reason])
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

    func testAFailedCheckAsksAgainAndOpensOnceTheOwnerConfirms() async throws {
        let (rig, model) = try await openedWithAccounts()
        let before = rig.authenticator.reasons.count
        rig.authenticator.fail(with: .authenticationFailed)
        let gate = SecretGate(.transferCodes)
        _ = await gate.open(with: model)
        XCTAssertEqual(gate.state, .failed(failedText))
        rig.authenticator.fail(with: nil)
        let stays = await gate.open(with: model)
        XCTAssertTrue(stays)
        XCTAssertTrue(gate.isOpen)
        XCTAssertEqual(asked(rig, since: before), [SecretRelease.transferCodes.reason, SecretRelease.transferCodes.reason])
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
