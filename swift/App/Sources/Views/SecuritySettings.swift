import SwiftUI

/// What the Security tab does with the result of a Touch ID change.
enum TouchIDChangeResponse: Equatable {
    case nothing
    /// Turning Touch ID on without a recovery passphrase: the passphrase sheet
    /// offers one first.
    case recoverySheet
    case failure(String)

    init(_ result: TouchIDChangeResult) {
        switch result {
        case .done, .cancelled: self = .nothing
        case .needsRecoveryPassphrase: self = .recoverySheet
        case .failed(let text): self = .failure(text)
        }
    }
}

extension AppModel {
    /// What the Security tab's Touch ID toggle does when it is switched.
    func toggleTouchID(_ on: Bool) async -> TouchIDChangeResponse {
        TouchIDChangeResponse(await setRequireBiometrics(on))
    }
}

/// The Security tab's row for a key change that waits on the recovery
/// passphrase.
struct PendingKeyChangeRow: Equatable {
    enum Action: Equatable {
        case finish
        case setRecoveryPassphrase
    }

    let action: Action
    let title: String
    let subtitle: String

    /// Nil unless a key change is pending. A vault without a recovery
    /// passphrase finishes once one is set.
    static func make(isRotationPending: Bool, hasRecoveryPassphrase: Bool) -> PendingKeyChangeRow? {
        guard isRotationPending else { return nil }
        guard hasRecoveryPassphrase else {
            return PendingKeyChangeRow(action: .setRecoveryPassphrase, title: "Set Recovery Passphrase…",
                                       subtitle: UserMessage.pendingKeyChangeNeedsPassphrase)
        }
        return PendingKeyChangeRow(action: .finish, title: "Finish Key Change…",
                                   subtitle: UserMessage.pendingKeyChangeFinish)
    }
}

/// Finishes a pending key change with the recovery passphrase the vault
/// already has.
struct FinishKeyChangeView: View {
    @EnvironmentObject var model: AppModel
    @Environment(\.dismiss) var dismiss
    var onFinished: (_ report: String?) -> Void = { _ in }
    @State private var passphrase = ""
    @State private var busy = false
    @State private var error: String?
    @FocusState private var focused: Bool

    init(onFinished: @escaping (_ report: String?) -> Void) {
        self.onFinished = onFinished
    }

    #if DEBUG
    init(passphrase: String, busy: Bool = false, error: String? = nil) {
        _passphrase = State(initialValue: passphrase)
        _busy = State(initialValue: busy)
        _error = State(initialValue: error)
    }
    #endif

    var body: some View {
        SheetScaffold("Finish Key Change",
                      footer: .confirm("Finish", enabled: !busy && !passphrase.isEmpty,
                                       cancel: { dismiss() }, perform: finish)) {
            Text(UserMessage.finishKeyChangeExplanation)
                .font(Typo.label(12)).foregroundStyle(Palette.textSecondary)
                .fixedSize(horizontal: false, vertical: true)
            if let line = model.oldBackupsDeletionLine(isKeyChange: true) {
                Text(line)
                    .font(Typo.label(12)).foregroundStyle(Palette.textSecondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            PassphraseField("Recovery passphrase", text: $passphrase, focus: $focused, onSubmit: finish)
            if let error { ErrorLine(error) }
        } leading: {
            SheetBusyLine(text: busy ? "Finishing…" : nil)
        }
        .disabled(busy)
        .background(CaptureShield())
        .onAppear { focused = true }
    }

    private func finish() {
        guard !busy, !passphrase.isEmpty else { return }
        busy = true
        error = nil
        Task {
            let token = model.noticeToken
            let failure = await model.finishPendingRotation(passphrase: passphrase)
            busy = false
            if let failure {
                error = failure
                return
            }
            // A cancelled prompt also returns nil; the change is still pending then.
            guard !model.isRotationPending else { return }
            onFinished(model.takeKeyChangeReport(since: token))
            dismiss()
        }
    }
}
