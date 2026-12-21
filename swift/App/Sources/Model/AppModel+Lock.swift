import Foundation
import os

/// The lock generation, readable off the main actor so a flow running there
/// can tell that the vault locked since it began.
final class LockGenerationSignal: Sendable {
    private let value = OSAllocatedUnfairLock(initialState: UInt64(0))

    var current: UInt64 { value.withLock { $0 } }

    func advance() { value.withLock { $0 &+= 1 } }

    func isCurrent(_ generation: UInt64) -> Bool { current == generation }
}

extension AppModel {
    static let lockRequiresAuthPrefKey = "tessera.lockRequiresAuth"

    var isOwnerAuthRequired: Bool {
        get { dependencies.defaults.bool(forKey: AppModel.lockRequiresAuthPrefKey) }
        set { dependencies.defaults.set(newValue, forKey: AppModel.lockRequiresAuthPrefKey) }
    }

    /// Whether `generation` is still the lock generation, for flows that run off the main actor.
    func isCurrentGeneration(_ generation: UInt64) -> @Sendable () -> Bool {
        let signal = lockSignal
        return { signal.isCurrent(generation) }
    }

    func lock(reason: LockReason = .manual) {
        lockSignal.advance()
        if reason.requiresOwnerAuth { isOwnerAuthRequired = true }
        guard !isLocked else { return }
        clearSession()
        postLock(reason: reason)
    }

    /// Drops the open vault and its key from memory. The caller advances the
    /// lock generation first.
    func clearSession() {
        vaultAccounts = []
        dek = nil
        appKey = nil
        appKeyWrapSalt = nil
        envelope = nil
        isRotationPending = false
        isLocked = true
        errorMessage = nil
        clearNotice()
        importReport = nil
        revealRequest = nil
        codeCache.removeAll()
    }

    func postLock(reason: LockReason) {
        NotificationCenter.default.post(name: .tesseraVaultDidLock, object: self,
                                        userInfo: ["reason": reason.rawValue])
    }
}
