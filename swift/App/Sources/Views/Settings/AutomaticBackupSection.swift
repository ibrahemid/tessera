import SwiftUI

struct AutomaticBackupSection: View {
    @ObservedObject var settings: BackupSettings
    @EnvironmentObject private var model: AppModel
    @State private var message: String?

    private var status: BackupStatus {
        BackupStatus.derive(folder: settings.folder,
                            hasPassphraseWrap: model.isLocked || model.hasRecoveryPassphrase,
                            last: settings.lastResult)
    }

    var body: some View {
        Section("Automatic backups") {
            switch settings.folder {
            case .none:
                LabeledContent("Folder", value: UserMessage.text(for: status))
            case .unavailable:
                ErrorLine(UserMessage.text(for: status))
            case .available(let url):
                LabeledContent("Folder") {
                    Text(model.homeRelative(url))
                        .font(Typo.code(11))
                        .textSelection(.enabled)
                        .lineLimit(1).truncationMode(.middle)
                }
                folderStatus
            }
            HStack(spacing: 8) {
                Button(settings.folder == .none ? "Choose folder…" : "Change folder…", action: chooseFolder)
                if settings.folder != .none {
                    Button("Turn off") {
                        message = nil
                        settings.turnOff()
                    }
                }
            }
            if let message { ErrorLine(message) }
        }
        .onAppear { settings.refresh() }
    }

    @ViewBuilder
    private var folderStatus: some View {
        switch status {
        case .ready(let last):
            if let failure = last?.failure {
                ErrorLine(failure)
            } else {
                let row = LabeledContent("Last backup", value: UserMessage.lastAutomaticBackup(last))
                if let fileName = last?.fileName { row.help(fileName) } else { row }
            }
            Text(UserMessage.text(for: status))
                .font(Typo.label(11)).foregroundStyle(Palette.textSecondary)
                .fixedSize(horizontal: false, vertical: true)
        case .needsPassphrase, .folderUnavailable:
            ErrorLine(UserMessage.text(for: status))
        case .off:
            EmptyView()
        }
    }

    private func chooseFolder() {
        guard let url = model.promptBackupFolder() else { return }
        message = settings.chooseFolder(url) ? nil : UserMessage.backupFolderNotKept
    }
}
