import SwiftUI

/// Reset with a backup in hand: the backup opens in memory first, and the reset
/// runs only after the person confirms what it holds. Until then nothing changes.
struct RestoreBeforeResetView: View {
    @EnvironmentObject var model: AppModel
    @Environment(\.dismiss) var dismiss
    @State private var file: URL?
    @State private var password = ""
    @State private var opened: OpenedBackup?
    @State private var busy = false
    @State private var error: String?
    private var after: String?
    @FocusState private var passwordFocused: Bool
    @State private var promptID = UUID()

    init() {}

    #if DEBUG
    init(file: URL?, password: String = "", opened: OpenedBackup? = nil, busy: Bool = false, error: String? = nil,
         after: String? = nil) {
        self.after = after
        _file = State(initialValue: file)
        _password = State(initialValue: password)
        _opened = State(initialValue: opened)
        _busy = State(initialValue: busy)
        _error = State(initialValue: error)
    }
    #endif

    static func primaryTitle(hasFile: Bool, isOpened: Bool) -> String {
        if isOpened { return UserMessage.resetAndRestoreAction }
        return hasFile ? "Open Backup" : "Choose File…"
    }

    var body: some View {
        SheetScaffold(UserMessage.resetAndRestoreTitle, footer: footer) {
            if let opened {
                confirmation(opened)
            } else {
                chooser
            }
            if let e = error { ErrorLine(e) }
        } leading: {
            SheetBusyLine(text: busyText)
        }
        .disabled(busy)
        .background(CaptureShield())
        .onAppear {
            model.markResetPrompt(promptID, isShown: true)
            passwordFocused = file != nil && opened == nil
        }
        .onDisappear { model.markResetPrompt(promptID, isShown: false) }
    }

    private var busyText: String? {
        guard busy else { return nil }
        return opened == nil ? "Decrypting…" : "Resetting…"
    }

    private var footer: SheetButtons {
        let cancel = SheetAction(title: UserMessage.cancelButton) { dismiss() }
        let title = Self.primaryTitle(hasFile: file != nil, isOpened: opened != nil)
        if let opened {
            return SheetButtons(cancel: cancel,
                                primary: SheetAction(title: title, enabled: !busy) { resetAndRestore(opened) },
                                primaryIsDefault: false)
        }
        return SheetButtons(cancel: cancel,
                            primary: SheetAction(title: title, enabled: !busy && (file == nil || !password.isEmpty),
                                                 perform: primary))
    }

    private var chooser: some View {
        Group {
            Text(UserMessage.resetAndRestoreIntro)
                .font(Typo.label(12)).foregroundStyle(Palette.textSecondary)
                .fixedSize(horizontal: false, vertical: true)
            if let file {
                fileRow(file)
                PassphraseField("Backup password", text: $password, focus: $passwordFocused, onSubmit: primary)
            }
        }
    }

    private func confirmation(_ backup: OpenedBackup) -> some View {
        Group {
            Text(UserMessage.resetAndRestoreSummary(fileName: backup.file.lastPathComponent,
                                                    accounts: backup.accounts.count))
                .font(Typo.label(13)).foregroundStyle(Palette.textPrimary)
                .fixedSize(horizontal: false, vertical: true)
            Text(model.resetConfirmation().removal + " " + (after ?? model.resetAndRestoreAfter))
                .font(Typo.label(12)).foregroundStyle(Palette.textSecondary)
                .fixedSize(horizontal: false, vertical: true)
        }
    }

    private func fileRow(_ file: URL) -> some View {
        HStack(spacing: 8) {
            Image(systemName: "doc").foregroundStyle(Palette.textSecondary)
                .accessibilityHidden(true)
            Text(file.lastPathComponent).font(Typo.code(12)).foregroundStyle(Palette.textPrimary)
                .lineLimit(1).truncationMode(.middle)
            Spacer()
            Button("Choose Another File…") { choose() }
                .buttonStyle(.plain).font(Typo.label(12)).foregroundStyle(Palette.accentInk)
        }
    }

    private func primary() {
        if file == nil { choose() } else { open() }
    }

    private func choose() {
        guard let url = model.chooseBackupFile() else { return }
        if let problem = BackupFile.problem(at: url) {
            error = problem
            file = nil
            return
        }
        error = nil
        file = url
        password = ""
        passwordFocused = true
    }

    private func open() {
        guard let file, !password.isEmpty, !busy else { return }
        busy = true
        error = nil
        Task {
            let outcome = await model.openBackup(at: file, password: password)
            busy = false
            switch outcome {
            case .failed(let text):
                error = text
            case .opened(let backup) where backup.accounts.isEmpty:
                error = UserMessage.backupHasNoAccounts
            case .opened(let backup):
                password = ""
                opened = backup
            }
        }
    }

    private func resetAndRestore(_ backup: OpenedBackup) {
        guard !busy else { return }
        busy = true
        error = nil
        Task {
            let outcome = await model.resetAndRestore(backup)
            busy = false
            switch outcome {
            case nil:
                if model.needsRecovery || model.needsReset {
                    error = model.errorMessage
                } else {
                    dismiss()
                }
            case .closed(let text)?:
                opened = nil
                error = text
                passwordFocused = true
            case .failed(let text):
                dismiss()
                model.present(.failure(text))
            case let restored?:
                dismiss()
                if let line = restored.line { model.present(.info(line)) }
            }
        }
    }
}
