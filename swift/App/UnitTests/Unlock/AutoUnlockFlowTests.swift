import Foundation
import XCTest
@testable import Tessera

@MainActor
private final class Stage {
    var presence: OwnerPresence
    init(_ presence: OwnerPresence) { self.presence = presence }
}

@MainActor
final class AutoUnlockFlowTests: XCTestCase {
    private static let front = OwnerPresence(isAppActive: true, isMainWindowVisible: true)

    private func makeController(_ model: AppModel, _ stage: Stage,
                                arguments: [String] = ["Tessera"]) -> AutoUnlockController {
        AutoUnlockController(model: model, arguments: arguments) { stage.presence }
    }

    private func away(after reason: LockReason) -> OwnerPresence {
        var presence = Self.front
        switch reason {
        case .screenLocked: presence.isScreenLocked = true
        case .sleep: presence.isAsleep = true
        case .sessionResigned: presence.isSessionActive = false
        case .manual, .idle, .quit, .keyChanged: presence.isAppActive = false
        }
        return presence
    }

    private func leaveAndReturn(_ stage: Stage, _ controller: AutoUnlockController,
                                away: OwnerPresence? = nil) {
        stage.presence = away ?? self.away(after: .manual)
        controller.presenceChanged()
        stage.presence = Self.front
        controller.presenceChanged()
    }

    /// A model with an open vault, in front of the owner, then locked for `reason`.
    private func lockedInFront(_ rig: ModelRig, _ reason: LockReason,
                               arguments: [String] = ["Tessera"]) async throws -> (AppModel, Stage, AutoUnlockController) {
        let model = try await rig.openedModel()
        let stage = Stage(Self.front)
        let controller = makeController(model, stage, arguments: arguments)
        controller.presenceChanged()
        model.lock(reason: reason)
        return (model, stage, controller)
    }

    // MARK: Returning

    func testEveryLockReasonUnlocksWhenTheOwnerReturns() async throws {
        for reason in [LockReason.manual, .idle, .screenLocked, .sleep, .sessionResigned, .quit, .keyChanged] {
            let rig = try makeModelRig()
            let (model, stage, controller) = try await lockedInFront(rig, reason)

            leaveAndReturn(stage, controller, away: away(after: reason))
            await waitUntil { !model.isLocked }

            let ownerChecks = reason.requiresOwnerAuth ? [AppModel.unlockReason] : []
            XCTAssertEqual(rig.authenticator.reasons, ownerChecks, reason.rawValue)
        }
    }

    func testTheLockCommandDoesNotPromptWhileTheAppStaysInFront() async throws {
        let rig = try makeModelRig()
        let (model, _, controller) = try await lockedInFront(rig, .manual)

        controller.presenceChanged()
        controller.presenceChanged()

        XCTAssertEqual(model.runningOpens, 0)
        XCTAssertTrue(model.isLocked)
        XCTAssertTrue(rig.authenticator.reasons.isEmpty)
    }

    // MARK: Cancel

    func testDismissingThePromptDoesNotPromptAgain() async throws {
        let rig = try makeModelRig()
        let (model, stage, controller) = try await lockedInFront(rig, .manual)
        rig.authenticator.fail(with: .userCancel)
        rig.hold.hold(.ownerCheck)

        leaveAndReturn(stage, controller)
        await waitUntil { rig.hold.waiting(.ownerCheck) == 1 }
        leaveAndReturn(stage, controller)
        rig.hold.release(.ownerCheck)
        await waitUntil { model.runningOpens == 0 }
        controller.presenceChanged()

        XCTAssertEqual(model.runningOpens, 0)
        XCTAssertTrue(model.isLocked)
        XCTAssertNil(model.errorMessage)
        XCTAssertEqual(rig.authenticator.reasons.count, 1)
    }

    func testACancelThatEndsBeforeTheAppReturnsDoesNotPromptAgain() async throws {
        let rig = try makeModelRig()
        let (model, stage, controller) = try await lockedInFront(rig, .manual)
        rig.authenticator.fail(with: .userCancel)
        rig.hold.hold(.ownerCheck)

        leaveAndReturn(stage, controller)
        await waitUntil { rig.hold.waiting(.ownerCheck) == 1 }
        stage.presence = away(after: .manual)
        controller.presenceChanged()
        rig.hold.release(.ownerCheck)
        await waitUntil { model.runningOpens == 0 }
        stage.presence = Self.front
        controller.presenceChanged()

        XCTAssertEqual(model.runningOpens, 0)
        XCTAssertTrue(model.isLocked)
        XCTAssertEqual(rig.authenticator.reasons.count, 1)
    }

    func testAfterACancelTheNextReturnPromptsAgain() async throws {
        let rig = try makeModelRig()
        let (model, stage, controller) = try await lockedInFront(rig, .manual)
        rig.authenticator.fail(with: .userCancel)

        leaveAndReturn(stage, controller)
        await waitUntil { model.runningOpens == 0 }
        XCTAssertTrue(model.isLocked)
        XCTAssertEqual(rig.authenticator.reasons.count, 1)

        rig.authenticator.fail(with: nil)
        leaveAndReturn(stage, controller)
        await waitUntil { !model.isLocked }
        XCTAssertEqual(rig.authenticator.reasons.count, 2)
    }

    func testOpeningThePanelAfterACancelPrompts() async throws {
        let rig = try makeModelRig()
        let (model, stage, controller) = try await lockedInFront(rig, .manual)
        rig.authenticator.fail(with: .userCancel)
        leaveAndReturn(stage, controller)
        await waitUntil { model.runningOpens == 0 }

        rig.authenticator.fail(with: nil)
        stage.presence.isPanelShown = true
        controller.panelOpened()
        await waitUntil { !model.isLocked }
        XCTAssertEqual(rig.authenticator.reasons.count, 2)
    }

    // MARK: Out of sight

    func testNoPromptWhileTheScreenIsLockedOrTheAppIsInactiveOrHidden() async throws {
        let rig = try makeModelRig()
        let (model, stage, controller) = try await lockedInFront(rig, .screenLocked)
        let outOfSight: [(inout OwnerPresence) -> Void] = [
            { $0.isScreenLocked = true },
            { $0.isSessionActive = false },
            { $0.isAppActive = false },
            { $0.isAppHidden = true },
            { $0.isAsleep = true },
            { $0.isMainWindowVisible = false },
        ]
        for change in outOfSight {
            stage.presence = Self.front
            change(&stage.presence)
            controller.presenceChanged()
            controller.panelOpened()
        }

        XCTAssertEqual(model.runningOpens, 0)
        XCTAssertTrue(model.isLocked)
    }

    // MARK: Excluded states

    func testNoPromptForAVaultThatIsNotPlainlyLocked() async throws {
        let states: [(String, (AppModel, ModelRig) -> Void)] = [
            ("opening", { model, _ in model.isOpening = true }),
            ("passphrase", { model, _ in model.needsPassphrase = true }),
            ("recovery", { model, _ in model.needsRecovery = true }),
            ("reset", { model, _ in model.needsReset = true }),
            ("unreachable", { model, _ in model.vaultUnreachable = true }),
            ("damaged", { model, rig in
                model.damagedVault = DamagedVaultInfo(vault: rig.vaultURL, backup: nil, rollback: nil)
            }),
            ("newer format", { model, rig in model.newerFormatVault = rig.vaultURL }),
            ("reset prompt", { model, _ in model.markResetPrompt(UUID(), isShown: true) }),
            ("reset running", { model, _ in model.runningResets = 1 }),
        ]
        for (name, apply) in states {
            let rig = try makeModelRig()
            let (model, stage, controller) = try await lockedInFront(rig, .manual)
            apply(model, rig)

            leaveAndReturn(stage, controller)
            controller.panelOpened()

            XCTAssertEqual(model.runningOpens, 0, name)
            XCTAssertTrue(model.isLocked, name)
            XCTAssertTrue(rig.authenticator.reasons.isEmpty, name)
        }
    }

    func testNoPromptWhenLaunchArgumentsDisableTheSession() async throws {
        let rig = try makeModelRig()
        let (model, stage, controller) = try await lockedInFront(rig, .manual, arguments: ["Tessera", "--selftest"])

        leaveAndReturn(stage, controller)
        controller.panelOpened()

        XCTAssertEqual(model.runningOpens, 0)
        XCTAssertTrue(model.isLocked)
    }

    func testNoPromptInDemoMode() {
        let model = AppModel(demo: .locked)
        let stage = Stage(away(after: .manual))
        let controller = makeController(model, stage)

        stage.presence = Self.front
        controller.presenceChanged()
        controller.panelOpened()

        XCTAssertEqual(model.runningOpens, 0)
        XCTAssertTrue(model.isLocked)
    }

    // MARK: Reset

    private func backupFile(_ issuers: [String]) throws -> URL {
        let url = try makeScratchDirectory().appendingPathComponent("tessera-backup.json")
        let accounts = issuers.map { VaultChange.stamped(VaultFixture.account("", issuer: $0, account: "me")) }
        try BackupExport.write(accounts, password: "backup-password", argon2: TestArgon2(), to: url)
        return url
    }

    private func returnsWithoutUnlock(_ model: AppModel, _ stage: Stage, _ controller: AutoUnlockController,
                                      line: UInt = #line) {
        leaveAndReturn(stage, controller)
        controller.panelOpened()
        XCTAssertEqual(model.runningOpens, 0, line: line)
        XCTAssertFalse(model.autoUnlockVault(arguments: ["Tessera"]).isPlainlyLocked, line: line)
    }

    func testReturningDuringTheResetsOwnerCheckDoesNotUnlockAndTheResetCompletes() async throws {
        let rig = try makeModelRig()
        let (model, stage, controller) = try await lockedInFront(rig, .manual)
        rig.hold.hold(.ownerCheck)

        model.resetTessera()
        await waitUntil { rig.hold.waiting(.ownerCheck) == 1 }
        returnsWithoutUnlock(model, stage, controller)
        rig.hold.release(.ownerCheck)
        await waitUntil { !model.isResetPending && model.runningOpens == 0 }
        controller.presenceChanged()

        XCTAssertEqual(rig.authenticator.reasons, [UserMessage.resetReason])
        XCTAssertFalse(rig.trash.moved.isEmpty)
        XCTAssertFalse(model.isLocked)
        XCTAssertNil(model.errorMessage)
    }

    func testReturningWhileTheResetConfirmationIsOpenDoesNotUnlockAndTheResetStaysPending() async throws {
        let rig = try makeModelRig()
        let (model, stage, controller) = try await lockedInFront(rig, .manual)
        let confirmation = UUID()

        model.markResetPrompt(confirmation, isShown: true)
        returnsWithoutUnlock(model, stage, controller)
        XCTAssertTrue(rig.authenticator.reasons.isEmpty)
        XCTAssertTrue(model.isLocked)

        model.resetTessera()
        model.markResetPrompt(confirmation, isShown: false)
        await waitUntil { !model.isResetPending && model.runningOpens == 0 }

        XCTAssertEqual(rig.authenticator.reasons, [UserMessage.resetReason])
        XCTAssertFalse(rig.trash.moved.isEmpty)
        XCTAssertFalse(model.isLocked)
    }

    func testCancellingTheResetConfirmationAfterAReturnDoesNotUnlock() async throws {
        let rig = try makeModelRig()
        let (model, stage, controller) = try await lockedInFront(rig, .manual)
        let confirmation = UUID()

        model.markResetPrompt(confirmation, isShown: true)
        returnsWithoutUnlock(model, stage, controller)
        model.markResetPrompt(confirmation, isShown: false)
        controller.presenceChanged()

        XCTAssertEqual(model.runningOpens, 0)
        XCTAssertTrue(model.isLocked)
        XCTAssertTrue(rig.authenticator.reasons.isEmpty)
        XCTAssertTrue(rig.trash.moved.isEmpty)
    }

    func testReturningWhileTheRestoreSheetIsOpenDoesNotUnlockAndTheRestoreCompletes() async throws {
        let rig = try makeModelRig()
        let (model, stage, controller) = try await lockedInFront(rig, .manual)
        let sheet = UUID()
        model.markResetPrompt(sheet, isShown: true)
        let url = try backupFile(["GitHub"])
        guard case .opened(let backup) = await model.openBackup(at: url, password: "backup-password") else {
            return XCTFail("backup didn't open")
        }

        returnsWithoutUnlock(model, stage, controller)
        rig.hold.hold(.ownerCheck)
        let reset = Task { await model.resetAndRestore(backup) }
        await waitUntil { rig.hold.waiting(.ownerCheck) == 1 }
        returnsWithoutUnlock(model, stage, controller)
        rig.hold.release(.ownerCheck)
        let outcome = await reset.value
        await model.settlePendingCommits()
        model.markResetPrompt(sheet, isShown: false)

        XCTAssertEqual(outcome, .restored(1))
        XCTAssertEqual(rig.authenticator.reasons, [UserMessage.resetReason])
        XCTAssertFalse(rig.trash.moved.isEmpty)
        XCTAssertEqual(model.vaultAccounts.map(\.issuer), ["GitHub"])
    }

    // MARK: Launch

    private func lockedOnDisk(_ rig: ModelRig) async throws {
        try await rig.openedModel().lock(reason: .manual)
    }

    /// Launches in front with the owner check held, runs `prompt` while it
    /// shows, then cancels it.
    private func cancelLaunchPrompt(_ rig: ModelRig, _ model: AppModel, _ controller: AutoUnlockController,
                                    during prompt: () -> Void = {}) async {
        rig.authenticator.fail(with: .userCancel)
        rig.hold.hold(.ownerCheck)
        let launch = Task { await model.openOnLaunch(arguments: ["Tessera"], autoUnlock: controller) }
        await waitUntil { rig.hold.waiting(.ownerCheck) == 1 }
        prompt()
        rig.hold.release(.ownerCheck)
        await launch.value
        XCTAssertTrue(model.isLocked)
        XCTAssertEqual(rig.authenticator.reasons.count, 1)
    }

    func testALaunchInFrontOpensRightAway() async throws {
        let rig = try makeModelRig()
        let model = rig.makeModel()
        let controller = makeController(model, Stage(Self.front))

        await model.openOnLaunch(arguments: ["Tessera"], autoUnlock: controller)

        XCTAssertFalse(model.isLocked)
        XCTAssertTrue(controller.state.isAppearanceOpen)
    }

    func testACancelledLaunchPromptDoesNotPromptAgainWhileInFront() async throws {
        let rig = try makeModelRig()
        try await lockedOnDisk(rig)
        let model = rig.makeModel()
        let stage = Stage(Self.front)
        let controller = makeController(model, stage)

        await cancelLaunchPrompt(rig, model, controller)
        controller.presenceChanged()
        controller.presenceChanged()

        XCTAssertEqual(model.runningOpens, 0)
        XCTAssertTrue(model.isLocked)
        XCTAssertEqual(rig.authenticator.reasons.count, 1)

        rig.authenticator.fail(with: nil)
        leaveAndReturn(stage, controller)
        await waitUntil { !model.isLocked }
        XCTAssertEqual(rig.authenticator.reasons.count, 2)
    }

    func testACancelledLaunchPromptDoesNotPromptAgainWhenTheAppReturnsFromThePrompt() async throws {
        let rig = try makeModelRig()
        try await lockedOnDisk(rig)
        let model = rig.makeModel()
        let stage = Stage(Self.front)
        let controller = makeController(model, stage)

        await cancelLaunchPrompt(rig, model, controller) {
            stage.presence = self.away(after: .manual)
            controller.presenceChanged()
        }
        stage.presence = Self.front
        controller.presenceChanged()
        controller.presenceChanged()

        XCTAssertEqual(model.runningOpens, 0)
        XCTAssertTrue(model.isLocked)
        XCTAssertEqual(rig.authenticator.reasons.count, 1)

        rig.authenticator.fail(with: nil)
        leaveAndReturn(stage, controller)
        await waitUntil { !model.isLocked }
        XCTAssertEqual(rig.authenticator.reasons.count, 2)
    }

    func testAnEventBeforeTheLaunchOpenPromptsOnce() async throws {
        let rig = try makeModelRig()
        try await lockedOnDisk(rig)
        let model = rig.makeModel()
        let controller = makeController(model, Stage(Self.front))

        controller.presenceChanged()
        await model.openOnLaunch(arguments: ["Tessera"], autoUnlock: controller)
        controller.presenceChanged()

        XCTAssertFalse(model.isLocked)
        XCTAssertEqual(rig.authenticator.reasons, [AppModel.unlockReason])
    }

    func testALaunchWhileAnUnlockRunsPromptsOnce() async throws {
        let rig = try makeModelRig()
        try await lockedOnDisk(rig)
        let model = rig.makeModel()
        model.deferLaunchOpen()
        rig.hold.hold(.ownerCheck)
        let controller = makeController(model, Stage(Self.front))

        controller.presenceChanged()
        await waitUntil { rig.hold.waiting(.ownerCheck) == 1 }
        await model.openOnLaunch(arguments: ["Tessera"], autoUnlock: controller)
        rig.hold.release(.ownerCheck)
        await waitUntil { model.runningOpens == 0 }

        XCTAssertFalse(model.isLocked)
        XCTAssertEqual(rig.authenticator.reasons, [AppModel.unlockReason])
    }

    func testALaunchOutOfSightShowsTheUnlockButtonAndWaitsForTheOwner() async throws {
        let rig = try makeModelRig()
        try await lockedOnDisk(rig)
        let model = rig.makeModel()
        let stage = Stage(away(after: .manual))
        let controller = makeController(model, stage)

        await model.openOnLaunch(arguments: ["Tessera"], autoUnlock: controller)
        controller.presenceChanged()

        XCTAssertTrue(model.isLocked)
        XCTAssertFalse(model.isOpening)
        XCTAssertEqual(model.autoUnlockVault(arguments: ["Tessera"]),
                       AutoUnlockVault(isPlainlyLocked: true, isUnlockRunning: false))
        XCTAssertEqual(model.runningOpens, 0)
        XCTAssertTrue(rig.authenticator.reasons.isEmpty)

        stage.presence = Self.front
        controller.presenceChanged()
        await waitUntil { !model.isLocked }
        XCTAssertEqual(rig.authenticator.reasons, [AppModel.unlockReason])
    }

    func testTheUnlockButtonOpensADeferredLaunch() async throws {
        let rig = try makeModelRig()
        try await lockedOnDisk(rig)
        let model = rig.makeModel()
        let controller = makeController(model, Stage(away(after: .manual)))

        await model.openOnLaunch(arguments: ["Tessera"], autoUnlock: controller)
        model.unlock()
        await waitUntil { !model.isLocked }

        XCTAssertEqual(rig.authenticator.reasons, [AppModel.unlockReason])
    }

    func testALaunchOutOfSightCreatesTheVaultOnceTheOwnerArrives() async throws {
        let rig = try makeModelRig()
        let model = rig.makeModel()
        let stage = Stage(OwnerPresence(isAppActive: true, isAppHidden: true, isMainWindowVisible: true))
        let controller = makeController(model, stage)

        await model.openOnLaunch(arguments: ["Tessera"], autoUnlock: controller)
        XCTAssertFalse(FileManager.default.fileExists(atPath: rig.vaultURL.path))

        stage.presence = Self.front
        controller.presenceChanged()
        await waitUntil { !model.isLocked }
        XCTAssertTrue(FileManager.default.fileExists(atPath: rig.vaultURL.path))
    }
}
