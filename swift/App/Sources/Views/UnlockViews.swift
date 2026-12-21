import SwiftUI

// MARK: Root

struct RootView: View {
    @EnvironmentObject var model: AppModel
    @AppStorage(AppModel.compactPrefKey) private var compact = false
    @State private var restoringBeforeReset = false
    var body: some View {
        ZStack {
            Palette.background.ignoresSafeArea()
            Group {
                if model.needsReset {
                    CannotOpenView(cause: .keyNotHere)
                } else if model.needsRecovery {
                    RecoveryView(onResetAndRestore: { restoringBeforeReset = true })
                } else if model.vaultUnreachable {
                    VaultUnreachableView()
                } else if model.isOpening {
                    LaunchView()
                } else if model.needsPassphrase {
                    PassphraseUnlockView()
                } else if model.isLocked, model.newerFormatVault != nil {
                    CannotOpenView(cause: .newerFormat)
                } else if model.isLocked, model.damagedVault != nil {
                    CannotOpenView(cause: .damaged)
                } else if model.isLocked {
                    UnlockView()
                } else {
                    VaultView()
                }
            }
        }
        .tint(Palette.accentFill)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(WindowConfigurator(compact: compact))
        .sheet(isPresented: $restoringBeforeReset) {
            RestoreBeforeResetView()
        }
        .task { await model.openOnLaunch() }
    }
}

// MARK: Launch / lock / reset

struct LaunchView: View {
    var body: some View {
        MosaicMark(side: 56)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}

/// The one confirm dialog in front of the destructive reset, shared by every
/// surface that offers it. Its wording comes from the model, because reset means
/// two different things: it deletes the built-in vault, but only disconnects an
/// external file the tess CLI owns. It shows once queued saves and automatic
/// backups settle, so it names the newest backup. Cancel is the default button.
extension View {
    func resetTesseraDialog(isPresented: Binding<Bool>, model: AppModel) -> some View {
        modifier(ResetTesseraDialog(isPresented: isPresented, model: model))
    }
}

private struct ResetTesseraDialog: ViewModifier {
    @Binding var isPresented: Bool
    let model: AppModel
    @State private var confirmation: ResetConfirmation?
    @State private var promptID = UUID()

    func body(content: Content) -> some View {
        let c = confirmation ?? model.resetConfirmation()
        content
            .confirmationDialog(c.title, isPresented: shown, titleVisibility: .visible) {
                Button(c.action, role: .destructive) { model.resetTessera() }
                Button("Cancel", role: .cancel) {}.keyboardShortcut(.defaultAction)
            } message: {
                Text(c.message)
            }
            .dialogSeverity(.critical)
            .task(id: isPresented) {
                guard isPresented else { return confirmation = nil }
                let prepared = await model.prepareResetConfirmation()
                if isPresented { confirmation = prepared }
            }
            .onChange(of: isPresented, initial: true) { _, shown in model.markResetPrompt(promptID, isShown: shown) }
            .onDisappear { model.markResetPrompt(promptID, isShown: false) }
    }

    private var shown: Binding<Bool> {
        Binding(get: { isPresented && confirmation != nil },
                set: { if !$0 { isPresented = false } })
    }
}

private struct CantUnlockLine: View {
    let reset: () -> Void
    var body: some View {
        HStack(spacing: 4) {
            Text("Can’t unlock?").foregroundStyle(Palette.textSecondary)
            Button("Reset Tessera…", action: reset)
                .buttonStyle(.plain).foregroundStyle(Palette.accentInk)
        }
        .font(Typo.label(12))
    }
}

struct ReservedErrorLine: View {
    let text: String?
    var body: some View {
        ZStack {
            ErrorLine(" ").hidden().accessibilityHidden(true)
            if let text { ErrorLine(text) }
        }
        .frame(maxWidth: 380)
    }
}

private struct UnlockLinkButton: View {
    let title: String
    var color = Palette.accentInk
    let action: () -> Void
    var body: some View {
        Button(title, action: action)
            .buttonStyle(.plain).font(Typo.label(12)).foregroundStyle(color)
    }
}

struct UnlockView: View {
    @EnvironmentObject var model: AppModel
    @State private var confirmReset = false
    var body: some View {
        VStack(spacing: 16) {
            Spacer()
            MosaicMark(side: 50)
            Text("Tessera is locked").font(Typo.display(20)).foregroundStyle(Palette.textPrimary)
            ReservedErrorLine(text: model.errorMessage)
            Button { model.unlock() } label: {
                Label(model.requireBiometrics ? "Unlock with Touch ID" : "Unlock",
                      systemImage: model.requireBiometrics ? "touchid" : "lock.open")
                    .font(Typo.label(13, .semibold)).foregroundStyle(Palette.onAccent)
                    .frame(maxWidth: 260).padding(.vertical, 10)
                    .background(Palette.accentFill, in: RoundedRectangle(cornerRadius: 10))
            }
            .buttonStyle(.plain)
            .keyboardShortcut(.defaultAction)
            CantUnlockLine { confirmReset = true }
            Spacer()
        }
        .padding(32)
        .resetTesseraDialog(isPresented: $confirmReset, model: model)
    }
}

/// Unlock for a vault whose key isn't on this Mac but that carries a passphrase
/// wrap, typically one created with the tess CLI.
struct PassphraseUnlockView: View {
    enum Action: Equatable, Identifiable {
        case retryTouchID, reset
        var id: Self { self }
    }

    static func actions(isRecovery: Bool) -> [Action] {
        isRecovery ? [.retryTouchID, .reset] : [.reset]
    }

    static func detail(isRecovery: Bool) -> String {
        isRecovery
            ? "This Mac’s Touch ID key didn’t open the vault. The key stops working when this Mac’s fingerprints change. Enter the recovery passphrase to open it and set Touch ID up again."
            : "It was created outside this app, for example with the tess CLI. After it opens once, Tessera unlocks it automatically."
    }

    static func fieldLabel(isRecovery: Bool) -> String {
        isRecovery ? "Recovery passphrase" : "Vault passphrase"
    }

    @EnvironmentObject var model: AppModel
    @State private var passphrase = ""
    @State private var unlocking = false
    @State private var confirmReset = false
    @FocusState private var fieldFocused: Bool
    var body: some View {
        VStack(spacing: 16) {
            Spacer()
            MosaicMark(side: 50)
            Text(model.passphraseIsRecovery ? "Touch ID can’t open this vault" : "This vault has a passphrase")
                .font(Typo.display(20)).foregroundStyle(Palette.textPrimary)
            Text(Self.detail(isRecovery: model.passphraseIsRecovery))
                .multilineTextAlignment(.center).font(Typo.label(13)).foregroundStyle(Palette.textSecondary)
                .frame(maxWidth: 360)
            ReservedErrorLine(text: model.errorMessage)
            PassphraseField(Self.fieldLabel(isRecovery: model.passphraseIsRecovery), text: $passphrase,
                            focus: $fieldFocused, onSubmit: unlock)
                .frame(maxWidth: 260)
            PrimaryButton(unlocking ? "Unlocking…" : "Unlock", enabled: !passphrase.isEmpty && !unlocking) { unlock() }
                .frame(maxWidth: 260)
            ForEach(Self.actions(isRecovery: model.passphraseIsRecovery)) { action in
                switch action {
                case .retryTouchID: UnlockLinkButton(title: UserMessage.tryTouchIDAgain) { model.retryUnlock() }
                case .reset: CantUnlockLine { confirmReset = true }
                }
            }
            Spacer()
        }
        .padding(32)
        .resetTesseraDialog(isPresented: $confirmReset, model: model)
        .onAppear { fieldFocused = true }
    }

    private func unlock() {
        guard !passphrase.isEmpty, !unlocking else { return }
        unlocking = true
        Task {
            await model.unlockWithPassphrase(passphrase)
            unlocking = false
        }
    }
}

/// A vault this Mac can't open, damaged, newer or without a key here:
/// restore a copy Tessera kept, open another vault file, or reset. A newer
/// vault offers the App Store in place of a reset.
struct CannotOpenView: View {
    @EnvironmentObject var model: AppModel
    let cause: DamagedVaultView.Cause
    @State private var confirmReset = false
    var body: some View {
        DamagedVaultView(cause: cause,
                         info: Self.info(for: cause, model: model),
                         displayPath: model.vaultDisplayName,
                         problem: model.errorMessage,
                         restore: { await model.restoreDamagedVault($0) },
                         openAnother: { model.openExistingVault() },
                         reset: reset)
            .resetTesseraDialog(isPresented: $confirmReset, model: model)
    }

    private var reset: (@MainActor () -> Void)? {
        guard cause != .newerFormat else { return nil }
        return { confirmReset = true }
    }

    static func info(for cause: DamagedVaultView.Cause, model: AppModel) -> DamagedVaultInfo {
        let bare = DamagedVaultInfo(vault: model.newerFormatVault ?? model.store.vaultURL, backup: nil, rollback: nil)
        return model.damagedVault ?? bare
    }
}

/// This Mac's Secure Enclave key didn't open the vault, most often because the
/// enrolled fingerprints changed, and there is no passphrase wrap to fall back to.
struct RecoveryView: View {
    enum Action: Equatable, Identifiable {
        case resetAndRestore, retryTouchID, openAnother, reset

        var id: Self { self }

        var title: String {
            switch self {
            case .resetAndRestore: return "Reset and Restore Backup…"
            case .retryTouchID: return UserMessage.tryTouchIDAgain
            case .openAnother: return "Open Another Vault File…"
            case .reset: return "Reset Tessera…"
            }
        }
    }

    static let actions: [Action] = [.resetAndRestore, .retryTouchID, .openAnother, .reset]
    static let detail = "This Mac’s Touch ID key didn’t open the vault, and the vault has no recovery passphrase. The key stops working when this Mac’s fingerprints change."

    @EnvironmentObject var model: AppModel
    var onResetAndRestore: @MainActor () -> Void = {}
    @State private var confirmReset = false
    var body: some View {
        VStack(spacing: 16) {
            Spacer()
            MosaicMark(side: 50)
            Text("Touch ID can’t open this vault").font(Typo.display(20)).foregroundStyle(Palette.textPrimary)
            Text(Self.detail)
                .multilineTextAlignment(.center).font(Typo.label(13)).foregroundStyle(Palette.textSecondary)
                .frame(maxWidth: 380)
            ReservedErrorLine(text: model.errorMessage)
            if let first = Self.actions.first {
                PrimaryButton(first.title) { run(first) }.frame(maxWidth: 260)
            }
            ForEach(Self.actions.dropFirst()) { action in
                UnlockLinkButton(title: action.title,
                                 color: action == .reset ? Palette.textSecondary : Palette.accentInk) { run(action) }
            }
            Spacer()
        }
        .padding(32)
        .resetTesseraDialog(isPresented: $confirmReset, model: model)
    }

    private func run(_ action: Action) {
        switch action {
        case .resetAndRestore:
            onResetAndRestore()
        case .retryTouchID:
            model.retryUnlock()
        case .openAnother:
            model.errorMessage = model.openExistingVault()
        case .reset:
            confirmReset = true
        }
    }
}

/// The external vault (a file shared with the tess CLI) is configured but can't
/// be read this launch. Never offers to delete it; only to relocate or detach.
struct VaultUnreachableView: View {
    @EnvironmentObject var model: AppModel
    var body: some View {
        VStack(spacing: 16) {
            Spacer()
            MosaicMark(side: 50)
            Text("Can’t reach your vault").font(Typo.display(20)).foregroundStyle(Palette.textPrimary)
            Text("The vault file you opened isn’t available. It may have moved, or the disk isn’t mounted.")
                .multilineTextAlignment(.center).font(Typo.label(13)).foregroundStyle(Palette.textSecondary)
                .frame(maxWidth: 360)
            ReservedErrorLine(text: model.errorMessage)
            PrimaryButton("Locate Vault…") { model.errorMessage = model.openExistingVault() }.frame(maxWidth: 260)
            UnlockLinkButton(title: "Use Built-in Vault", color: Palette.textSecondary) { model.useBuiltInVault() }
            Spacer()
        }
        .padding(32)
    }
}
