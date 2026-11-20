import AppKit
import Foundation
import TesseraCore
import UniformTypeIdentifiers

extension AppModel {
    /// Live accounts in vault order; only the ids in `selectedIDs` for the selection scope.
    func accountsToExport(_ scope: ExportScope, selectedIDs: Set<String>) -> [Account] {
        switch scope {
        case .all: return accounts
        case .selected: return accounts.filter { selectedIDs.contains($0.id) }
        }
    }

    func prepareExport(_ format: ExportFormat, accounts: [Account],
                       batchID: Int32 = Int32.random(in: .min ... .max)) throws -> ExportJob {
        guard !accounts.isEmpty else { throw ExportError.nothingToExport }
        return try ExportJob(format: format, accounts: accounts, batchID: batchID)
    }

    func planExport(_ format: ExportFormat, accounts: [Account]) throws -> ExportPlan {
        guard !accounts.isEmpty else { throw ExportError.nothingToExport }
        return try ExportPlan(format: format, accounts: accounts)
    }

    /// Asks for the Mac's owner and where to save, then writes the export
    /// owner-only. The secrets are rendered only once the owner confirms.
    /// - Parameter render: renders the export; `prepareExport` when nil.
    func exportAccounts(_ format: ExportFormat, scope: ExportScope, selectedIDs: Set<String>,
                        render: ((ExportFormat, [Account]) throws -> ExportJob)? = nil) async -> ExportResult {
        guard !isLocked else { return .cancelled }
        let generation = lockGeneration
        let selected = accountsToExport(scope, selectedIDs: selectedIDs)
        let plan: ExportPlan
        do {
            plan = try planExport(format, accounts: selected)
        } catch {
            return .failed(UserMessage.text(for: error, context: .export))
        }
        guard !plan.names.isEmpty else {
            return .exported(ExportOutcome(written: [], exported: 0, skipped: plan.skipped))
        }
        switch await confirmOwner(to: .exportAccounts) {
        case .passed: break
        case .cancelled: return .cancelled
        case .failed(let text): return .failed(text)
        }
        guard !isLocked, lockSignal.isCurrent(generation) else { return .cancelled }
        let job: ExportJob
        do {
            job = try render?(format, selected) ?? prepareExport(format, accounts: selected)
        } catch {
            return .failed(UserMessage.text(for: error, context: .export))
        }
        let targets: [ExportTarget]
        switch job.rendered.output {
        case .files(let files):
            guard let file = files.first, let url = chooseExportFile(named: file.name) else { return .cancelled }
            targets = [ExportTarget(url: url, content: .data(file.data))]
        case .transferCodes(let codes):
            guard let folder = chooseExportFolder(for: format) else { return .cancelled }
            let existing = ExportFiles.namesToReplace(job.names) { ExportFiles.exists($0, in: folder) }
            if !existing.isEmpty, !confirmReplace(existing, in: folder) { return .cancelled }
            targets = codes.map {
                ExportTarget(url: folder.appendingPathComponent($0.name, isDirectory: false), content: .qrCode($0.uri))
            }
        }
        guard !isLocked, lockSignal.isCurrent(generation) else { return .cancelled }
        do {
            let written = try await Task.detached(priority: .userInitiated) {
                try ExportTarget.write(targets)
            }.value
            return .exported(ExportOutcome(written: written, exported: job.exported, skipped: job.skipped))
        } catch {
            return .failed(UserMessage.text(for: error, context: .export, url: targets.first?.url))
        }
    }

    private func chooseExportFile(named name: String) -> URL? {
        let panel = NSSavePanel()
        panel.nameFieldStringValue = name
        if let type = UTType(filenameExtension: (name as NSString).pathExtension) {
            panel.allowedContentTypes = [type]
        }
        return panel.runModal() == .OK ? panel.url : nil
    }

    private func chooseExportFolder(for format: ExportFormat) -> URL? {
        let panel = NSOpenPanel()
        panel.canChooseFiles = false
        panel.canChooseDirectories = true
        panel.canCreateDirectories = true
        panel.allowsMultipleSelection = false
        panel.prompt = "Save Here"
        panel.message = "Choose a folder for the \(format.title) images."
        return panel.runModal() == .OK ? panel.url : nil
    }

    private func confirmReplace(_ names: [String], in folder: URL) -> Bool {
        let alert = NSAlert()
        alert.alertStyle = .warning
        if names.count == 1 {
            alert.messageText = "Replace \(names[0])?"
            alert.informativeText = "A file with that name is already in \(folder.lastPathComponent)."
        } else {
            alert.messageText = "Replace \(names.count) images in \(folder.lastPathComponent)?"
            alert.informativeText = names.joined(separator: "\n")
        }
        alert.addButton(withTitle: "Replace")
        alert.addButton(withTitle: "Cancel")
        return alert.runModal() == .alertFirstButtonReturn
    }
}

/// One file an export writes and what goes in it.
struct ExportTarget: Sendable {
    enum Content: Sendable {
        case data(Data)
        case qrCode(String)
    }

    let url: URL
    let content: Content

    /// Writes every target owner-only, in order; returns the files written.
    static func write(_ targets: [ExportTarget]) throws(ExportError) -> [URL] {
        var written: [URL] = []
        for target in targets {
            let data: Data
            switch target.content {
            case .data(let bytes):
                data = bytes
            case .qrCode(let uri):
                guard let png = png(uri) else { throw .write(target.url, errno: EIO) }
                data = png
            }
            do throws(VaultWriteError) {
                try DurableFile.writePrivate(data, to: target.url)
            } catch {
                if case .io(_, _, let code) = error { throw .write(target.url, errno: code) }
                throw .write(target.url, errno: EIO)
            }
            written.append(target.url)
        }
        return written
    }

    /// A transfer code as a PNG, rendered as the QR sheet shows it.
    static func png(_ uri: String) -> Data? {
        guard let image = QRImage.generate(from: uri),
              let cg = image.cgImage(forProposedRect: nil, context: nil, hints: nil) else { return nil }
        return NSBitmapImageRep(cgImage: cg).representation(using: .png, properties: [:])
    }
}
