import SwiftUI
import TesseraCore

/// Writes the live accounts, or the selection, in another authenticator's format.
struct ExportAccountsView: View {
    @EnvironmentObject var model: AppModel
    @Environment(\.dismiss) var dismiss
    let selectedIDs: Set<String>
    @State private var format: ExportFormat = .aegis
    @State private var scope: ExportScope
    @State private var busy = false
    @State private var finished: (format: ExportFormat, outcome: ExportOutcome)?
    @State private var error: String?
    @State private var showingCodes = false

    init(selectedIDs: Set<String> = []) {
        self.selectedIDs = selectedIDs
        _scope = State(initialValue: selectedIDs.isEmpty ? .all : .selected)
    }

    #if DEBUG
    init(selectedIDs: Set<String> = [], format: ExportFormat, finished: ExportOutcome? = nil, error: String? = nil) {
        self.selectedIDs = selectedIDs
        _scope = State(initialValue: selectedIDs.isEmpty ? .all : .selected)
        _format = State(initialValue: format)
        _finished = State(initialValue: finished.map { (format, $0) })
        _error = State(initialValue: error)
    }
    #endif

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text("Export accounts").font(Typo.display(18)).foregroundStyle(Palette.textPrimary)
            if let finished {
                report(finished.format, finished.outcome)
                HStack {
                    Spacer()
                    ActionButton("Done") { dismiss() }
                }
            } else {
                form
                if let error { ErrorLine(error) }
                footer
            }
        }
        .disabled(busy)
        .padding(20).frame(width: 400).background(Palette.background)
        .onChange(of: model.isLocked) { _, locked in if locked { dismiss() } }
        .sheet(isPresented: $showingCodes) {
            TransferQRView(accounts: model.accountsToExport(scope, selectedIDs: selectedIDs))
                .environmentObject(model)
        }
    }

    private var form: some View {
        VStack(alignment: .leading, spacing: 12) {
            Picker("Format", selection: $format) {
                ForEach(ExportFormat.allCases) { Text($0.title).tag($0) }
            }
            .fixedSize()
            if !selectedIDs.isEmpty {
                Picker("Accounts", selection: $scope) {
                    Text("Selected (\(model.accountsToExport(.selected, selectedIDs: selectedIDs).count))")
                        .tag(ExportScope.selected)
                    Text("All (\(model.accounts.count))").tag(ExportScope.all)
                }
                .pickerStyle(.segmented)
                .fixedSize()
            }
            ErrorLine(format.writesFolder
                      ? "These codes aren’t encrypted. Anyone who scans them can generate your codes."
                      : "This file isn’t encrypted. Anyone who opens it can generate your codes.")
                .fixedSize(horizontal: false, vertical: true)
        }
        .onChange(of: format) { _, _ in error = nil }
        .onChange(of: scope) { _, _ in error = nil }
    }

    private var footer: some View {
        HStack(spacing: 10) {
            if busy {
                ProgressView().controlSize(.small)
                Text("Exporting…").font(Typo.label(12)).foregroundStyle(Palette.textSecondary)
            }
            Spacer()
            Button("Cancel") { dismiss() }.buttonStyle(.plain).foregroundStyle(Palette.textSecondary)
                .keyboardShortcut(.cancelAction)
            if format.writesFolder {
                Button("Show QR Codes…") { showingCodes = true }
                ActionButton("Save Images…", action: export)
            } else {
                ActionButton("Export…", action: export)
            }
        }
    }

    @ViewBuilder
    private func report(_ format: ExportFormat, _ outcome: ExportOutcome) -> some View {
        if outcome.written.isEmpty {
            ErrorLine(ExportSkip.noneWritten(outcome.skipped, format: format))
                .fixedSize(horizontal: false, vertical: true)
        } else {
            StatusLine(Self.summary(format, outcome))
                .fixedSize(horizontal: false, vertical: true)
        }
        if !outcome.skipped.isEmpty { ExportSkipList(skipped: outcome.skipped) }
    }

    static func summary(_ format: ExportFormat, _ outcome: ExportOutcome) -> String {
        let accounts = outcome.exported == 1 ? "1 account" : "\(outcome.exported) accounts"
        guard let first = outcome.written.first else { return "" }
        if format.writesFolder {
            let images = outcome.written.count == 1 ? "1 image" : "\(outcome.written.count) images"
            return "Saved \(accounts) as \(images) in \(first.deletingLastPathComponent().lastPathComponent)."
        }
        return "Exported \(accounts) to \(first.lastPathComponent)."
    }

    private func export() {
        guard !busy else { return }
        busy = true
        error = nil
        let chosen = format
        Task {
            let result = await model.exportAccounts(chosen, scope: scope, selectedIDs: selectedIDs)
            busy = false
            switch result {
            case .exported(let outcome): finished = (chosen, outcome)
            case .cancelled: break
            case .failed(let text): error = text
            }
        }
    }
}
