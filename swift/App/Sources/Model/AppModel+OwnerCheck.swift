import Foundation

/// A flow that takes secrets out of the vault. Its reason completes the
/// system dialog’s “Tessera is trying to …”.
enum SecretRelease: CaseIterable, Sendable {
    case exportAccounts, plainTextExport, transferCodes, setupKey, copySetupKey, copySetupLink
    case encryptedExport, twoWayMerge

    var reason: String {
        switch self {
        case .exportAccounts: return "export your accounts without encryption"
        case .plainTextExport: return "export your accounts as plain text"
        case .transferCodes: return "show your accounts as QR codes"
        case .setupKey: return "show the setup key for an account"
        case .copySetupKey: return "copy a setup key"
        case .copySetupLink: return "copy a setup link"
        case .encryptedExport: return "export an encrypted backup"
        case .twoWayMerge: return "copy your accounts into another vault file"
        }
    }
}

enum OwnerCheck: Equatable {
    case passed
    case cancelled
    case failed(String)
}

extension AppModel {
    /// The one owner check in front of every flow that takes secrets out of
    /// the vault, asked once per action before any panel or sheet shows a
    /// secret. A lock while it is up counts as a cancel.
    func confirmOwner(to release: SecretRelease) async -> OwnerCheck {
        guard !isLocked else { return .cancelled }
        let generation = lockGeneration
        do {
            try await dependencies.authenticator.authenticate(reason: release.reason)
        } catch {
            guard !isLocked, lockSignal.isCurrent(generation),
                  let text = UserMessage.textUnlessCancelled(for: error, context: .export) else { return .cancelled }
            return .failed(text)
        }
        guard !isLocked, lockSignal.isCurrent(generation) else { return .cancelled }
        return .passed
    }
}

/// The owner check a sheet that shows secrets runs as it opens. The sheet
/// shows them only once the check passes, and closes on a cancel.
@MainActor
final class SecretGate: ObservableObject {
    enum State: Equatable {
        case checking
        case open
        case failed(String)
    }

    @Published private(set) var state: State = .checking
    let release: SecretRelease
    private var isAsking = false

    init(_ release: SecretRelease) {
        self.release = release
    }

    #if DEBUG
    /// A gate fixed in `state` that never asks, for screenshots.
    init(_ release: SecretRelease, fixed state: State) {
        self.release = release
        self.state = state
        isAsking = true
    }
    #endif

    var isOpen: Bool { state == .open }

    /// Asks the owner unless the sheet is already open or asking. False when
    /// the sheet should close.
    func open(with model: AppModel) async -> Bool {
        guard state != .open, !isAsking else { return true }
        isAsking = true
        defer { isAsking = false }
        state = .checking
        switch await model.confirmOwner(to: release) {
        case .passed:
            state = .open
            return true
        case .cancelled:
            return false
        case .failed(let text):
            state = .failed(text)
            return true
        }
    }
}
