import Foundation
import AppKit
import UniformTypeIdentifiers
import TesseraCore

enum BackupExportOutcome: Equatable {
    case saved(URL)
    case cancelled
    case failed(String)
}

enum BackupRestoreOutcome: Equatable {
    case restored(Int)
    /// Every account in the backup is already in the vault.
    case nothingNew(Int)
    case failed(String)
    /// The backup no longer applies; it opens again with its password.
    case closed(String)

    /// Result line for the screen that started the restore.
    var line: String? {
        switch self {
        case .restored(let n): return "Restored \(n) account\(n == 1 ? "" : "s")."
        case .nothingNew(0): return UserMessage.backupHasNoAccounts
        case .nothingNew(let n):
            return n == 1 ? "The account in this backup is already in your vault."
                          : "All \(n) accounts in this backup are already in your vault."
        case .failed, .closed: return nil
        }
    }
}

/// A backup decrypted in memory, before anything is written.
struct OpenedBackup: Equatable {
    let file: URL
    /// The backup's accounts outside the Trash.
    let accounts: [Account]
    /// The vault and lock state when it opened; a reset for any other
    /// discards it.
    let target: ResetTarget
}

enum BackupOpenOutcome: Equatable {
    case opened(OpenedBackup)
    case failed(String)
}

struct BackupReadError: Error, Equatable {
    let message: String
}

/// Checks a file is a Tessera encrypted backup before asking for its password.
enum BackupFile {
    /// Why `url` can't be restored with a password, or nil when it can.
    static func problem(at url: URL) -> String? {
        do {
            return problem(in: try read(url))
        } catch {
            return error.message
        }
    }

    /// The contents of `url`, within the input limit for files.
    static func read(_ url: URL) throws(BackupReadError) -> Data {
        let scoped = url.startAccessingSecurityScopedResource()
        defer { if scoped { url.stopAccessingSecurityScopedResource() } }
        do {
            return try InputFile.read(url, limit: .fileBytes)
        } catch let limit as InputLimitError {
            throw BackupReadError(message: UserMessage.text(for: limit))
        } catch {
            throw BackupReadError(message: "Couldn’t read \(url.lastPathComponent).")
        }
    }

    static func problem(in data: Data) -> String? {
        guard let env = try? Envelope.decode(data) else {
            return "That file isn’t a Tessera backup."
        }
        guard env.hasPassphraseWrap else {
            return UserMessage.text(for: VaultError.noPassphraseWrap, context: .restore)
        }
        return nil
    }
}

enum BackupExport {
    static func write(_ accounts: [Account], password: String, argon2: Argon2idProvider, to url: URL) throws {
        let data = try Envelope.create(accounts: accounts, passphrase: password, argon2: argon2).encoded()
        try DurableFile.writeVaultCopy(data, to: url)
    }
}

/// The result line of a plain text export and the accounts it left out.
struct LinkExportReport: Equatable {
    let notice: AppModel.Notice
    var skipped: [ExportSkip] = []

    static func noneExported(_ skipped: [ExportSkip]) -> LinkExportReport {
        LinkExportReport(notice: .failure(ExportSkip.noAccountsExported), skipped: skipped)
    }
}

enum LinkExport {
    static func body(for accounts: [Account]) -> String {
        accounts.compactMap { try? OTPAuth.format($0) }.joined(separator: "\n") + "\n"
    }

    static func write(_ accounts: [Account], to url: URL) throws(VaultWriteError) {
        try DurableFile.writePrivate(Data(body(for: accounts).utf8), to: url)
    }
}

extension AppModel {
    // MARK: Encrypted backup

    /// Why this vault can't be exported as an encrypted backup, or nil when it can.
    var backupExportProblem: String? {
        UnknownTypeGuard.blocksChanges(vaultAccounts) ? UserMessage.unknownTypeBlocksBackupExport : nil
    }

    /// Ask where to save a backup. Comes before the password work so a cancel
    /// never pays the argon2 cost.
    func chooseBackupDestination() -> URL? {
        promptSave(name: "tessera-backup.json", types: [.json],
                   message: "Encrypted with the backup password. Keep the file and the password.")
    }

    /// Write an encrypted, password-wrapped copy of the current accounts to
    /// `url` once the Mac's owner confirms. Restorable with that password here
    /// and by the tess CLI. The argon2 work runs off the main thread.
    func exportBackup(to url: URL, password: String) async -> BackupExportOutcome {
        if let problem = backupExportProblem { return .failed(problem) }
        guard password.count >= PasswordRule.minLength else {
            return .failed(PasswordRule.text(for: .tooShort, noun: "password"))
        }
        switch await confirmOwner(to: .encryptedExport) {
        case .passed: break
        case .cancelled: return .cancelled
        case .failed(let text): return .failed(text)
        }
        let accts = vaultAccounts
        let a = argon2
        do {
            try await Task.detached(priority: .userInitiated) {
                try BackupExport.write(accts, password: password, argon2: a, to: url)
            }.value
            backupLedger.recordExport(forVaultAt: store.vaultURL.path)
            return .saved(url)
        } catch {
            return .failed(UserMessage.text(for: error, context: .export, url: url))
        }
    }

    /// Ask for a backup file to restore, starting in the automatic backup
    /// folder when one is set.
    func chooseBackupFile() -> URL? {
        promptOpen(types: [.json], message: "Choose a Tessera backup.", allowsOther: true,
                   directory: backupSettings.folderURL).first
    }

    /// Decrypt the Tessera encrypted backup at `url` with its password
    /// (argon2 off the main thread). Changes nothing.
    func openBackup(at url: URL, password: String) async -> BackupOpenOutcome {
        let target = resetTarget
        let data: Data
        do {
            data = try BackupFile.read(url)
        } catch {
            return .failed(error.message)
        }
        if let problem = BackupFile.problem(in: data) { return .failed(problem) }
        do {
            let a = argon2
            let imported = try await Task.detached(priority: .userInitiated) { () -> [Account] in
                try Envelope.decode(data).open(passphrase: password, argon2: a)
            }.value
            return .opened(OpenedBackup(file: url, accounts: Account.live(imported), target: target))
        } catch {
            return .failed(UserMessage.text(for: error, context: .restore))
        }
    }

    /// Restore accounts from the Tessera encrypted backup at `url` into the
    /// current vault, skipping exact duplicates.
    func restoreBackup(from url: URL, password: String) async -> BackupRestoreOutcome {
        switch await openBackup(at: url, password: password) {
        case .failed(let text): return .failed(text)
        case .opened(let backup): return await restoreAccounts(backup.accounts)
        }
    }

    /// Merge a backup's accounts into the open vault, skipping exact duplicates.
    func restoreAccounts(_ live: [Account]) async -> BackupRestoreOutcome {
        let candidates: [Account]
        let outcome: CommitOutcome
        do {
            candidates = try restoreCandidates(live)
            guard !candidates.isEmpty else { return .nothingNew(live.count) }
            outcome = try await stage(VaultChange.appendingNew(candidates), onFailure: .reload).value
        } catch {
            return .failed(UserMessage.text(for: error, context: .save))
        }
        switch outcome {
        case .committed(let committed):
            let ids = Set(candidates.map(\.id))
            let added = committed.accounts.filter { ids.contains($0.id) }.count
            return added == 0 ? .nothingNew(live.count) : .restored(added)
        case .failed(let error):
            return .failed(UserMessage.text(for: error, context: .save))
        }
    }

    // MARK: Plain text export

    /// Export every account as plaintext otpauth:// links, the format any
    /// authenticator can import, once the Mac's owner confirms. The secrets are
    /// readable, so the panel says so. A lock while the panel is up writes nothing.
    /// Accounts of a type this version does not support are left out and listed.
    /// - Parameter chooseFile: asks where to save; the save panel when nil.
    func exportPlaintextLinks(chooseFile: (@MainActor () async -> URL?)? = nil) async -> LinkExportReport? {
        guard !accounts.isEmpty else { return nil }
        let planned = ExportSkip.withoutUnknownTypes(accounts)
        guard !planned.supported.isEmpty else { return .noneExported(planned.skipped) }
        switch await confirmOwner(to: .plainTextExport) {
        case .passed: break
        case .cancelled: return nil
        case .failed(let text): return LinkExportReport(notice: .failure(text))
        }
        let generation = lockGeneration
        let chosen: URL?
        if let chooseFile {
            chosen = await chooseFile()
        } else {
            chosen = promptSave(name: "tessera-accounts.txt", types: [.plainText],
                                message: "Plain text. Anyone with this file can read the setup keys and generate your codes.")
        }
        guard let url = chosen, !isLocked, lockSignal.isCurrent(generation) else { return nil }
        let (exported, skipped) = ExportSkip.withoutUnknownTypes(accounts)
        guard !exported.isEmpty else { return .noneExported(skipped) }
        do {
            try LinkExport.write(exported, to: url)
            return LinkExportReport(
                notice: .info("Exported \(exported.count) link\(exported.count == 1 ? "" : "s") to \(url.lastPathComponent)"),
                skipped: skipped)
        } catch {
            return LinkExportReport(notice: .failure(UserMessage.text(for: error, context: .export, url: url)))
        }
    }

    // MARK: QR image

    /// Save the account's QR image as a PNG. A lock while the panel is up
    /// writes nothing. Returns what went wrong, nil when saved or cancelled.
    /// - Parameter chooseFile: asks where to save; the save panel when nil.
    func saveQRImage(_ image: NSImage, for account: Account,
                     chooseFile: (@MainActor () async -> URL?)? = nil) async -> String? {
        guard !isLocked else { return nil }
        let generation = lockGeneration
        let chosen: URL?
        if let chooseFile {
            chosen = await chooseFile()
        } else {
            chosen = promptSave(name: "\(account.displayName).png", types: [.png])
        }
        guard let url = chosen, !isLocked, lockSignal.isCurrent(generation) else { return nil }
        do {
            try QRImage.writePNG(image, to: url)
            return nil
        } catch {
            return UserMessage.text(for: error, context: .export, url: url)
        }
    }

    private func promptSave(name: String, types: [UTType], message: String? = nil) -> URL? {
        let panel = NSSavePanel()
        panel.nameFieldStringValue = name
        panel.allowedContentTypes = types
        if let message { panel.message = message }
        return panel.runModal() == .OK ? panel.url : nil
    }

    func promptOpen(types: [UTType], message: String, multiple: Bool = false, allowsOther: Bool = false,
                    directory: URL? = nil) -> [URL] {
        let panel = NSOpenPanel()
        panel.allowedContentTypes = types
        panel.allowsMultipleSelection = multiple
        panel.allowsOtherFileTypes = allowsOther
        panel.message = message
        if let directory { panel.directoryURL = directory }
        return panel.runModal() == .OK ? panel.urls : []
    }

    /// Ask for the automatic backup folder.
    func promptBackupFolder() -> URL? {
        let panel = NSOpenPanel()
        panel.canChooseFiles = false
        panel.canChooseDirectories = true
        panel.canCreateDirectories = true
        panel.allowsMultipleSelection = false
        panel.prompt = "Choose"
        panel.message = "Tessera saves an encrypted backup here after each change."
        if let folder = backupSettings.folderURL { panel.directoryURL = folder }
        return panel.runModal() == .OK ? panel.url : nil
    }

    /// Backup accounts not already in the vault, with fresh ids so a restore
    /// never collides, stamped and validated.
    private func restoreCandidates(_ parsed: [Account]) throws -> [Account] {
        var seen = DuplicateKeys.live(in: vaultAccounts)
        var candidates: [Account] = []
        for var a in parsed where seen.insert(DuplicateKeys.key(a)).inserted {
            a.id = ""
            a = stamped(a)
            try a.validate()
            candidates.append(a)
        }
        return candidates
    }
}
