import SwiftUI

struct AutomaticBackupSection: View {
    @ObservedObject var settings: BackupSettings
    @EnvironmentObject private var model: AppModel
    @State private var message: String?
    @State private var confirmingDelete = false

    private var status: BackupStatus {
        BackupStatus.derive(folder: settings.folder, path: settings.folderPath,
                            hasPassphraseWrap: model.isLocked || model.hasRecoveryPassphrase,
                            last: settings.lastResult)
    }

    private var folderName: String {
        if case .available(let url) = settings.folder { return model.homeRelative(url) }
        return UserMessage.backupFolderName(settings.folderPath)
    }

    var body: some View {
        Section("Automatic backups") {
            switch settings.folder {
            case .none:
                Text(UserMessage.text(for: status))
                    .fixedSize(horizontal: false, vertical: true)
            case .unavailable:
                if let path = settings.folderPath { folderRow(UserMessage.backupFolderName(path)) }
                ErrorLine(UserMessage.text(for: status))
                    .fixedSize(horizontal: false, vertical: true)
            case .available(let url):
                folderRow(model.homeRelative(url))
                folderStatus
            }
            if settings.undecidedFiles > 0 { undecidedRow(settings.undecidedFiles) }
            HStack(spacing: 8) {
                Button(settings.folder == .none ? "Choose Folder…" : "Change Folder…", action: chooseFolder)
                if settings.folder != .none {
                    Button("Turn Off") {
                        message = nil
                        settings.turnOff()
                    }
                }
            }
            if let message { ErrorLine(message) }
        }
        .onAppear { settings.refresh() }
        .confirmationDialog(UserMessage.deleteUndecidedTitle(settings.undecidedFiles, folder: folderName),
                            isPresented: $confirmingDelete, titleVisibility: .visible) {
            Button("Delete", role: .destructive) { model.deleteOldKeyBackups() }
            Button("Cancel", role: .cancel) {}.keyboardShortcut(.defaultAction)
        } message: {
            Text(UserMessage.deleteUndecidedMessage(settings.undecidedFiles))
        }
    }

    private func folderRow(_ path: String) -> some View {
        LabeledContent("Folder") {
            Text(path)
                .font(Typo.code(11))
                .textSelection(.enabled)
                .lineLimit(1).truncationMode(.middle)
                .help(path)
        }
    }

    @ViewBuilder
    private var folderStatus: some View {
        switch status {
        case .ready(let last):
            if let failure = last?.failure {
                ErrorLine(failure)
                    .fixedSize(horizontal: false, vertical: true)
            } else {
                let row = LabeledContent("Last backup", value: UserMessage.lastAutomaticBackup(last))
                if let fileName = last?.fileName { row.help(fileName) } else { row }
            }
            if last?.notDurable == true {
                Text(UserMessage.backupNotDurable(folder: folderName))
                    .font(Typo.label(11)).foregroundStyle(Palette.textSecondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            Text(UserMessage.text(for: status))
                .font(Typo.label(11)).foregroundStyle(Palette.textSecondary)
                .fixedSize(horizontal: false, vertical: true)
        case .needsPassphrase, .folderUnavailable:
            ErrorLine(UserMessage.text(for: status))
                .fixedSize(horizontal: false, vertical: true)
        case .off:
            EmptyView()
        }
    }

    private func undecidedRow(_ count: Int) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            ErrorLine(UserMessage.undecidedBackupsRow(count, folder: folderName))
                .fixedSize(horizontal: false, vertical: true)
            HStack(spacing: 8) {
                Button(UserMessage.deleteUndecidedButton(count), role: .destructive) { confirmingDelete = true }
                    .foregroundStyle(Palette.warning)
                Button(UserMessage.keepUndecidedButton(count)) { model.keepOldKeyBackups() }
            }
        }
    }

    private func chooseFolder() {
        guard let url = model.promptBackupFolder() else { return }
        message = model.chooseBackupFolder(url) ? nil : UserMessage.backupFolderNotKept
    }
}
