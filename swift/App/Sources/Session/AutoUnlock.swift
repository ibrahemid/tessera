import Foundation

/// What the owner can see of Tessera right now.
struct OwnerPresence: Equatable, Sendable {
    var isAppActive = false
    var isAppHidden = false
    var isScreenLocked = false
    var isSessionActive = true
    var isAsleep = false
    var isMainWindowVisible = false
    var isPanelShown = false

    /// The main window or the menu bar panel is in front of the owner.
    var isPresented: Bool {
        isAppActive && !isAppHidden && !isScreenLocked && isSessionActive && !isAsleep
            && (isMainWindowVisible || isPanelShown)
    }
}

/// The vault as automatic unlock sees it.
struct AutoUnlockVault: Equatable, Sendable {
    /// Locked, with the Unlock button as the only way forward.
    var isPlainlyLocked: Bool
    /// An open is running or queued.
    var isUnlockRunning: Bool
    /// A reset is confirmed and running, or its confirmation or the
    /// restore-before-reset sheet is on screen.
    var isResetPending = false
}

enum AutoUnlockEvent: Equatable, Sendable {
    /// The app, its windows, the screen or the session changed.
    case presenceChanged
    /// The owner opened the menu bar panel.
    case panelOpened
    /// The launch open started in front of the owner.
    case launchOpenStarted
}

/// Starts the Unlock button's unlock once each time a plainly locked vault
/// comes in front of the owner. An appearance ends when the owner leaves.
/// Leaving while an unlock runs or a reset is pending is a system prompt taking
/// focus, so it does not end the appearance, and dismissing the prompt never
/// prompts again. Nothing starts while a reset is pending.
struct AutoUnlock: Equatable, Sendable {
    private(set) var isAppearanceOpen = false

    struct Decision: Equatable, Sendable {
        var state: AutoUnlock
        var startsUnlock: Bool
    }

    static func decide(_ state: AutoUnlock, on event: AutoUnlockEvent, presence: OwnerPresence,
                       vault: AutoUnlockVault) -> Decision {
        guard presence.isPresented else {
            let staysOpen = state.isAppearanceOpen && (vault.isUnlockRunning || vault.isResetPending)
            return Decision(state: AutoUnlock(isAppearanceOpen: staysOpen), startsUnlock: false)
        }
        let isNewAppearance = !state.isAppearanceOpen || event == .panelOpened
        let startsUnlock = event != .launchOpenStarted && isNewAppearance && vault.isPlainlyLocked
            && !vault.isUnlockRunning && !vault.isResetPending
        return Decision(state: AutoUnlock(isAppearanceOpen: true), startsUnlock: startsUnlock)
    }
}

/// Feeds presence changes to `AutoUnlock` and starts the model's unlock when
/// it decides to.
@MainActor
final class AutoUnlockController {
    private let model: AppModel
    private let arguments: [String]
    private let presence: @MainActor () -> OwnerPresence
    private(set) var state = AutoUnlock()

    init(model: AppModel, arguments: [String] = CommandLine.arguments,
         presence: @escaping @MainActor () -> OwnerPresence) {
        self.model = model
        self.arguments = arguments
        self.presence = presence
    }

    var isOwnerPresent: Bool { presence().isPresented }

    func presenceChanged() { handle(.presenceChanged) }

    func panelOpened() { handle(.panelOpened) }

    func launchOpenStarted() { handle(.launchOpenStarted) }

    private func handle(_ event: AutoUnlockEvent) {
        let decision = AutoUnlock.decide(state, on: event, presence: presence(),
                                         vault: model.autoUnlockVault(arguments: arguments))
        state = decision.state
        if decision.startsUnlock { model.unlock() }
    }
}

extension AppModel {
    func autoUnlockVault(arguments: [String] = CommandLine.arguments) -> AutoUnlockVault {
        let isPlainlyLocked = isLocked && !isResetPending && !needsPassphrase && !needsRecovery && !needsReset
            && !vaultUnreachable && damagedVault == nil && newerFormatVault == nil && !isDemo && AppSession.isEnabled(arguments: arguments)
        return AutoUnlockVault(isPlainlyLocked: isPlainlyLocked,
                               isUnlockRunning: runningOpens > 0 || isOpening, isResetPending: isResetPending)
    }
}
