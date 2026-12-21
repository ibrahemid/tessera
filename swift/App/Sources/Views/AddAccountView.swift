import SwiftUI
import UniformTypeIdentifiers
import TesseraCore

// MARK: Add account

struct AddAccountView: View {
    @EnvironmentObject var model: AppModel
    @Environment(\.dismiss) var dismiss
    @Environment(\.openURL) private var openURL
    @State private var input = ""
    @State private var showManual = false
    @State private var manual = ManualEntry()
    @State private var scanning = false
    @State private var dropTargeted = false
    @State private var restoreFile: URL?
    /// The field's text when the shown report was produced, so an edit after it offers Add again.
    @State private var reportInput = ""
    @State private var importStopped = false
    @FocusState private var inputFocused: Bool
    @FocusState private var issuerFocused: Bool
    /// Opened to show the report of an import started elsewhere (a drop on the
    /// main window), so appearing keeps that report.
    private let keepReport: Bool
    /// A Tessera backup found by that import, offered for restore on appear.
    private let pendingBackup: URL?
    /// Classification and readout are derived once per edit, not per render:
    /// parsing a pasted migration blob or app export on every body evaluation
    /// was the most expensive thing this sheet did.
    @State private var kind: InputDetect.InputKind = .invalid
    @State private var readout: String?

    init(keepReport: Bool = false, pendingBackup: URL? = nil) {
        self.keepReport = keepReport
        self.pendingBackup = pendingBackup
    }

    init(prefill: String) {
        _input = State(initialValue: prefill)
        keepReport = false
        pendingBackup = nil
    }

    #if DEBUG
    init(input: String, manual: Bool = false, keepReport: Bool = false, entry: ManualEntry? = nil,
         importStopped: Bool = false) {
        _input = State(initialValue: input)
        _importStopped = State(initialValue: importStopped)
        _showManual = State(initialValue: manual)
        _manual = State(initialValue: entry ?? ManualEntry(secret: manual ? input : ""))
        self.keepReport = keepReport
        self.pendingBackup = nil
    }
    #endif

    private var trimmed: String { input.trimmingCharacters(in: .whitespacesAndNewlines) }
    private var isSetupKey: Bool { kind == .setupKey }
    private var importing: Bool { model.isImporting || model.importProgress != nil }
    private var addedCount: Int { importing ? 0 : model.importReport?.added ?? 0 }

    static func title(manual: Bool) -> String { manual ? "Add Account" : "Add Accounts" }

    /// Once anything was added the sheet closes with Done; Add returns only after the text changes.
    static func footer(added: Int, inputEdited: Bool, primary: SheetAction,
                       close: @escaping () -> Void) -> SheetButtons {
        guard added > 0 else { return SheetButtons(cancel: SheetAction(title: "Cancel", perform: close), primary: primary) }
        guard inputEdited else { return .done(close) }
        return SheetButtons(cancel: SheetAction(title: "Done", perform: close), primary: primary)
    }

    private var footer: SheetButtons {
        if showManual {
            return SheetButtons(cancel: SheetAction(title: "Cancel") { dismiss() },
                               primary: SheetAction(title: "Add", enabled: manual.canAdd) { addManual() })
        }
        let primary = SheetAction(title: isSetupKey ? "Continue" : "Add",
                                  enabled: !trimmed.isEmpty && !importing) { primaryAction() }
        return Self.footer(added: addedCount, inputEdited: input != reportInput, primary: primary) { dismiss() }
    }

    var body: some View {
        SheetScaffold(Self.title(manual: showManual), width: SheetWidth.wide, footer: footer) {
            if showManual {
                Button { showManual = false; model.errorMessage = nil } label: {
                    Label("Back to Paste", systemImage: "chevron.left").font(Typo.label(12, .medium))
                }
                .buttonStyle(.plain).foregroundStyle(Palette.accentInk)
                ManualEntryForm(entry: $manual, issuerFocused: $issuerFocused)
            } else {
                primaryField
                secondaryActions
                resultArea
            }
        }
        .background(CaptureShield())
        .onDrop(of: [.fileURL], isTargeted: $dropTargeted) { handleDrop($0) }
        .overlay { if dropTargeted { FileDropHighlight() } }
        .onAppear {
            model.errorMessage = nil; model.notice = nil
            if !keepReport { model.importReport = nil }
            reportInput = input
            if showManual { issuerFocused = true } else { inputFocused = true }
            if let pendingBackup { restoreFile = pendingBackup }
        }
        .onChange(of: input, initial: true) { _, text in reclassify(text) }
        .sheet(isPresented: Binding(get: { restoreFile != nil }, set: { if !$0 { restoreFile = nil } })) {
            RestoreBackupView(file: restoreFile) { line in
                model.present(.info(line))
                if model.importReport?.hasDetail != true { dismiss() }
            }
        }
    }

    @ViewBuilder private var primaryField: some View {
        Text("Paste a setup link, an app or Google Authenticator export, or a setup key. One per line.")
            .font(Typo.label(12)).foregroundStyle(Palette.textSecondary)
            .fixedSize(horizontal: false, vertical: true)
        FieldBox {
            TextField("otpauth://…", text: $input, axis: .vertical).lineLimit(3...8)
                .autocorrectionDisabled()
                .focused($inputFocused)
        }
        if let r = readout {
            Text(r).font(Typo.label(11, .medium)).foregroundStyle(Palette.textSecondary)
        }
    }

    @ViewBuilder private var secondaryActions: some View {
        HStack(spacing: 16) {
            Button {
                scanning = true
                Task { defer { scanning = false }
                    do {
                        let payloads = try await QRCapture.scanScreen()
                        finish(await model.importReporting(payloads.joined(separator: "\n")))
                    } catch { model.errorMessage = UserMessage.text(for: error, context: .scan) } }
            } label: {
                Label(scanning ? "Scanning…" : "Scan Screen", systemImage: "qrcode.viewfinder").font(Typo.label(12, .medium))
            }.buttonStyle(.plain).foregroundStyle(Palette.accentInk).disabled(scanning || importing)
            Button {
                let urls = model.chooseImportFiles()
                Task { await importFiles(urls) }
            } label: {
                Label("Import from Images or Files…", systemImage: "doc.text").font(Typo.label(12, .medium))
            }.buttonStyle(.plain).foregroundStyle(Palette.accentInk).disabled(scanning || importing)
        }
    }

    @ViewBuilder private var resultArea: some View {
        if let p = model.importProgress {
            ImportProgressView(progress: p) { model.stopImport() }
        } else if let report = model.importReport, !report.isEmpty {
            ImportReportView(report: report)
        } else if importStopped {
            StatusLine(UserMessage.importStopped)
        } else if let e = model.errorMessage {
            ErrorLine(e).fixedSize(horizontal: false, vertical: true)
            if e == UserMessage.screenRecordingDenied {
                Button("Open Privacy Settings") { openURL(UserMessage.screenRecordingSettingsURL) }
                    .buttonStyle(.plain).font(Typo.label(12, .medium)).foregroundStyle(Palette.accentInk)
            }
        }
    }

    private func primaryAction() {
        if isSetupKey {
            manual.secret = trimmed
            model.errorMessage = nil
            model.importReport = nil
            showManual = true
            issuerFocused = true
        } else {
            let text = input
            Task { finish(await model.importReporting(text), reporting: text) }
        }
    }

    private func addManual() {
        if manual.add(to: model) { dismiss() }
    }

    /// Dismiss on a clean result, accounts added or already in the vault; stay
    /// so the per-item report stays visible when anything failed.
    private func finish(_ added: Bool, reporting text: String? = nil) {
        importStopped = false
        reportInput = text ?? input
        guard let report = model.importReport, !report.needsReview, added || report.duplicates > 0 else { return }
        dismiss()
    }

    /// A Tessera backup among the files opens the restore sheet; otherwise the
    /// same rule as the paste path.
    private func importFiles(_ urls: [URL]) async {
        guard !urls.isEmpty else { return }
        importStopped = false
        let result = await model.importFiles(urls)
        if result.stopped {
            importStopped = true
        } else if let backup = result.backup {
            restoreFile = backup
        } else {
            finish(result.added > 0)
        }
    }

    /// Classify the field once per edit and build the factual one-line readout of
    /// what it holds.
    private func reclassify(_ text: String) {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { kind = .invalid; readout = nil; return }
        kind = InputDetect.classify(text)
        switch kind {
        case .otpauth: readout = "Setup link"
        case .migration:
            let n = (try? Migration.parse(text).count) ?? 0
            readout = n > 0 ? "Google Authenticator export (\(n) account\(n == 1 ? "" : "s"))"
                            : "Google Authenticator export"
        case .exportJSON, .exportCSV, .exportBinary:
            if let found = try? Importers.parse(Data(text.utf8)) {
                let n = found.accounts.count
                readout = "\(found.source) export (\(n) account\(n == 1 ? "" : "s"))"
            } else {
                readout = "App export"
            }
        case .setupKey: readout = "Setup key"
        case .invalid:
            readout = (trimmed.count >= 4 && !text.contains(where: \.isNewline)) ? "Not recognized" : nil
        }
    }

    private func handleDrop(_ providers: [NSItemProvider]) -> Bool {
        guard !importing else { return false }
        loadDroppedURLs(providers) { urls in
            Task { await importFiles(urls) }
        }
        return true
    }
}

/// Per-item outcome of a bulk import: what was added, what failed, and a
/// scrollable list of anything that did not import (source and reason, never a full secret).
struct ImportReportView: View {
    let report: ImportSummary
    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            if let added = report.addedText { StatusLine(added) }
            if let problems = report.problemText { ErrorLine(problems) }
            if report.hasDetail {
                ScrollView {
                    VStack(alignment: .leading, spacing: 4) {
                        ForEach(report.failures) { f in
                            HStack(alignment: .firstTextBaseline, spacing: 6) {
                                Text(f.source).font(Typo.label(11, .medium)).foregroundStyle(Palette.textSecondary)
                                Text(f.reason)
                                    .font(Typo.label(11)).foregroundStyle(Palette.textSecondary)
                                    .fixedSize(horizontal: false, vertical: true)
                                Spacer(minLength: 0)
                            }
                        }
                    }.frame(maxWidth: .infinity, alignment: .leading)
                }.frame(maxHeight: 120)
            }
            if let note = report.listNote {
                Text(note).font(Typo.label(11)).foregroundStyle(Palette.textSecondary)
            }
        }
        .padding(.horizontal, 11).padding(.vertical, 9)
        .background(Palette.surfaceHi, in: RoundedRectangle(cornerRadius: 9))
        .overlay(RoundedRectangle(cornerRadius: 9).stroke(Palette.border, lineWidth: 1))
    }
}

/// Files read so far in a running import, and Stop.
struct ImportProgressView: View {
    let progress: ImportProgress
    var stop: () -> Void = {}
    var body: some View {
        HStack(spacing: 12) {
            VStack(alignment: .leading, spacing: 6) {
                ProgressView(value: Double(progress.done), total: Double(max(progress.total, 1)))
                Text(Self.text(for: progress))
                    .font(Typo.label(11)).foregroundStyle(Palette.textSecondary)
            }
            .accessibilityElement(children: .combine)
            Button("Stop", action: stop)
                .buttonStyle(.bordered).controlSize(.small)
                .disabled(progress.isStopping)
        }
    }

    static func text(for progress: ImportProgress) -> String {
        if progress.isStopping { return "Stopping…" }
        return progress.total == 1 ? "Reading 1 file…"
            : "Reading \(min(progress.done + 1, progress.total)) of \(progress.total) files…"
    }
}

/// What the manual form holds: names, the setup key and the code parameters.
struct ManualEntry: Equatable {
    var issuer = ""
    var account = ""
    var secret = ""
    var parameters = ParameterDraft()

    var canAdd: Bool { !secret.isEmpty && !(issuer.isEmpty && account.isEmpty) }

    @MainActor func add(to model: AppModel) -> Bool {
        model.addManual(type: parameters.type, issuer: issuer, account: account, secretBase32: secret,
                        algorithm: parameters.algorithm, digits: parameters.digits,
                        period: parameters.period, counter: parameters.counter)
    }
}

struct ManualEntryForm: View {
    @EnvironmentObject var model: AppModel
    @Binding var entry: ManualEntry
    var issuerFocused: FocusState<Bool>.Binding

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            LabeledField("Issuer") {
                TextField("Issuer", text: $entry.issuer).focused(issuerFocused)
            }
            LabeledField("Account") {
                TextField("Account", text: $entry.account).autocorrectionDisabled()
            }
            LabeledField("Setup key") {
                TextField("Setup key", text: $entry.secret)
                    .font(entry.secret.isEmpty ? Typo.label(13) : Typo.code(13)).autocorrectionDisabled()
            }
            CodeParameterGrid(draft: $entry.parameters)
            if let e = model.errorMessage { ErrorLine(e) }
        }
    }
}
