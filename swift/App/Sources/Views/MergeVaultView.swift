import SwiftUI
import TesseraCore

/// Merges this vault with another vault file, in one or both directions.
struct MergeVaultView: View {
    @EnvironmentObject var model: AppModel
    @Environment(\.dismiss) var dismiss
    @State private var file: FileState?
    @State private var direction: MergeDirection = .intoThisVault
    @State private var passphrase = ""
    @State private var busy: String?
    @State private var error: String?
    @State private var report: MergeReport?
    @FocusState private var passphraseFocused: Bool
    #if DEBUG
    private var showsPassphrase = false
    #endif

    private enum FileState {
        case opened(MergeSource)
        case needsPassphrase(MergeCandidate)

        var candidate: MergeCandidate {
            switch self {
            case .opened(let source): return source.candidate
            case .needsPassphrase(let candidate): return candidate
            }
        }

        var needsPassphrase: Bool {
            if case .needsPassphrase = self { return true }
            return false
        }
    }

    init() {}

    #if DEBUG
    init(fileName: String, version: Int = 1, needsPassphrase: Bool = false, direction: MergeDirection = .intoThisVault,
         passphrase: String = "", showsPassphrase: Bool = false, error: String? = nil, report: MergeReport? = nil) {
        if let made = try? Envelope.createUnwrapped(accounts: []) {
            var envelope = made.0
            envelope.version = version
            let candidate = MergeCandidate(url: URL(fileURLWithPath: "/tmp").appendingPathComponent(fileName),
                                           envelope: envelope)
            _file = State(initialValue: needsPassphrase ? .needsPassphrase(candidate)
                                                        : .opened(MergeSource(candidate: candidate, dek: made.1)))
        }
        _direction = State(initialValue: direction)
        _passphrase = State(initialValue: passphrase)
        self.showsPassphrase = showsPassphrase
        _error = State(initialValue: error)
        _report = State(initialValue: report)
    }
    #endif

    var body: some View {
        SheetScaffold("Merge with Vault File", footer: footer) {
            if let report {
                reportLines(report)
                if let error { ErrorLine(error).fixedSize(horizontal: false, vertical: true) }
            } else {
                Text("An account in both files keeps the copy changed most recently.")
                    .font(Typo.label(12)).foregroundStyle(Palette.textSecondary)
                    .fixedSize(horizontal: false, vertical: true)
                if let file { setup(file) }
                if let error { ErrorLine(error).fixedSize(horizontal: false, vertical: true) }
            }
        } leading: {
            if let busy {
                ProgressView().controlSize(.small)
                Text(busy).font(Typo.label(12)).foregroundStyle(Palette.textSecondary)
            }
        }
        .disabled(busy != nil)
        .background(CaptureShield())
        .onChange(of: model.isLocked) { _, locked in if locked { dismiss() } }
    }

    private var footer: SheetButtons {
        guard report != nil else {
            return SheetButtons(cancel: SheetAction(title: "Cancel") { dismiss() },
                               primary: SheetAction(title: file == nil ? "Choose File…" : "Merge",
                                                    enabled: busy == nil && canRun, perform: primary))
        }
        var retry: MergeSource?
        if error != nil, case .opened(let source)? = file { retry = source }
        return Self.reportFooter(canRetry: retry != nil, close: { dismiss() },
                                 retry: { if let retry { merge(retry) } })
    }

    /// After a merge that stopped partway, Merge Again runs it once more; otherwise Done closes.
    static func reportFooter(canRetry: Bool, close: @escaping () -> Void,
                             retry: @escaping () -> Void) -> SheetButtons {
        guard canRetry else { return .done(close) }
        return SheetButtons(cancel: SheetAction(title: "Done", perform: close),
                           primary: SheetAction(title: "Merge Again", perform: retry))
    }

    @ViewBuilder
    private func setup(_ file: FileState) -> some View {
        HStack(spacing: 8) {
            Image(systemName: "doc").foregroundStyle(Palette.textSecondary)
                .accessibilityHidden(true)
            Text(file.candidate.url.lastPathComponent).font(Typo.code(12)).foregroundStyle(Palette.textPrimary)
                .lineLimit(1).truncationMode(.middle)
            Spacer()
            Button("Choose Another File…") { choose() }
                .buttonStyle(.plain).font(Typo.label(12)).foregroundStyle(Palette.accentInk)
        }
        Picker("Merge", selection: $direction) {
            ForEach(MergeDirection.allCases) { Text($0.title).tag($0) }
        }
        .pickerStyle(.radioGroup)
        if direction.writesThere && file.candidate.isVersion1 {
            ErrorLine(Self.formatWarning)
                .fixedSize(horizontal: false, vertical: true)
        }
        if file.needsPassphrase {
            Text("Enter the passphrase for this file.")
                .font(Typo.label(12)).foregroundStyle(Palette.textSecondary)
                .fixedSize(horizontal: false, vertical: true)
            passphraseField
        }
    }

    private var passphraseField: PassphraseField {
        let field = PassphraseField("Passphrase", text: $passphrase, focus: $passphraseFocused, onSubmit: primary)
        #if DEBUG
        if showsPassphrase { return field.showingText() }
        #endif
        return field
    }

    private var canRun: Bool {
        guard let file else { return true }
        return !file.needsPassphrase || !passphrase.isEmpty
    }

    @ViewBuilder
    private func reportLines(_ report: MergeReport) -> some View {
        if let here = report.here {
            StatusLine("This vault: \(Self.phrase(here)).").fixedSize(horizontal: false, vertical: true)
        }
        if let there = report.there, let file {
            StatusLine("\(file.candidate.url.lastPathComponent): \(Self.phrase(there)).")
                .fixedSize(horizontal: false, vertical: true)
        }
    }

    static let formatWarning = "Merging into the other file or both ways can move it to vault format 2, "
        + "which Tessera and tess before 1.2.0 can’t open."

    static func phrase(_ side: MergeSideReport) -> String {
        let duplicates = side.duplicate == 1 ? "duplicate skipped" : "duplicates skipped"
        let parts = [(side.added, "added"), (side.updated, "updated"), (side.trashed, "moved to the Trash"),
                     (side.unchanged, "unchanged"), (side.duplicate, duplicates), (side.invalid, "invalid")]
            .filter { $0.0 > 0 }
            .map { "\($0.0) \($0.1)" }
        return parts.isEmpty ? "no accounts to merge" : parts.joined(separator: ", ")
    }

    private func primary() {
        guard busy == nil, canRun else { return }
        switch file {
        case nil: choose()
        case .needsPassphrase(let candidate)?: unlockThenMerge(candidate)
        case .opened(let source)?: merge(source)
        }
    }

    private func choose() {
        guard let url = model.chooseMergeFile() else { return }
        busy = "Opening…"
        error = nil
        passphrase = ""
        Task {
            let opening = await model.prepareMergeSource(url)
            busy = nil
            switch opening {
            case .opened(let source): file = .opened(source)
            case .needsPassphrase(let candidate):
                file = .needsPassphrase(candidate)
                passphraseFocused = true
            case .failed(let text):
                file = nil
                error = text
            }
        }
    }

    private func unlockThenMerge(_ candidate: MergeCandidate) {
        busy = "Opening…"
        error = nil
        let entered = passphrase
        Task {
            let opening = await model.unlockMergeSource(candidate, passphrase: entered)
            switch opening {
            case .opened(let source):
                passphrase = ""
                file = .opened(source)
                merge(source)
            case .needsPassphrase, .failed:
                busy = nil
                if case .failed(let text) = opening { error = text }
            }
        }
    }

    private func merge(_ source: MergeSource) {
        busy = "Merging…"
        error = nil
        let chosen = direction
        Task {
            let result = await model.mergeVault(with: source, direction: chosen)
            busy = nil
            switch result {
            case .merged(let done): report = done
            case .cancelled: break
            case .failed(let text, let partial):
                error = text
                if partial.here != nil || partial.there != nil { report = partial }
            }
        }
    }
}
