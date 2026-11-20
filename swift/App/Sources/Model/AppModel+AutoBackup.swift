import Foundation
import TesseraCore

extension AppModel {
    private static let autoBackupWriter = AutoBackupWriter()

    func backUpCommit(_ committed: CommittedVault) {
        guard !isDemo else { return }
        let envelope = committed.envelope
        let appKeySalt = appKeyWrapSalt
        let hasRecovery = envelope.wraps.contains { $0.isPassphraseWrap && $0.salt != appKeySalt }
        let isRotation = committed.isRotation
        let vault = store.location.fileURL
        let at = Date()
        let previous = persistence.backupTail
        persistence.backupTail = Task { @MainActor in
            await previous?.value
            await self.writeBackup(envelope, isRotation: isRotation, hasRecovery: hasRecovery, vault: vault, at: at)
        }
    }

    func settlePendingBackups() async {
        while let tail = persistence.backupTail {
            await tail.value
            if persistence.backupTail == tail { return }
        }
    }

    private func writeBackup(_ envelope: Envelope, isRotation: Bool, hasRecovery: Bool, vault: URL,
                             at: Date) async {
        let settings = backupSettings
        if settings.folder == .unavailable { settings.refresh() }
        if isRotation { persistence.isBackupRotationPending = true }
        let folder = settings.folder
        let outcome: Result<BackupResult, AutoBackupError>
        switch folder {
        case .none:
            persistence.isBackupRotationPending = false
            return
        case .unavailable:
            outcome = .failure(.folderUnavailable)
        case .available(let url):
            if hasRecovery {
                outcome = await Self.autoBackupWriter.write(envelope, rotated: persistence.isBackupRotationPending,
                                                            at: at, folder: url, vault: vault)
            } else {
                outcome = .failure(.needsPassphrase)
            }
        }
        guard settings.folder == folder else { return }
        if case .success = outcome { persistence.isBackupRotationPending = false }
        recordBackup(outcome, at: at)
    }

    private func recordBackup(_ outcome: Result<BackupResult, AutoBackupError>, at: Date) {
        let previous = backupSettings.lastResult
        backupSettings.record(outcome, at: at)
        guard let next = backupSettings.lastResult, BackupStatus.isFirstFailure(next, after: previous),
              let text = next.failure else { return }
        present(.failure(text), source: .background)
    }
}
