import AppKit
import SwiftUI
import TesseraCore

/// Google Authenticator transfer codes, one batch at a time. The codes carry
/// the secrets, so the sheet stays out of screen capture, shows them only
/// once the Mac's owner confirms, and closes on lock.
struct TransferQRView: View {
    @EnvironmentObject var model: AppModel
    @Environment(\.dismiss) var dismiss
    private let accounts: [Account]
    @StateObject private var batches: TransferBatches
    @StateObject private var gate: SecretGate
    @State private var images: [String: NSImage] = [:]

    init(accounts: [Account]) {
        self.accounts = accounts
        _batches = StateObject(wrappedValue: TransferBatches())
        _gate = StateObject(wrappedValue: SecretGate(.transferCodes))
    }

    #if DEBUG
    init(accounts: [Account], batchID: Int32, showing index: Int, gate state: SecretGate.State = .open) {
        self.accounts = accounts
        let batches = TransferBatches(batchID: batchID)
        if state == .open {
            batches.load(accounts)
            batches.show(index)
        }
        _batches = StateObject(wrappedValue: batches)
        _gate = StateObject(wrappedValue: SecretGate(.transferCodes, fixed: state))
    }
    #endif

    static let previousShortcut = KeyboardShortcut("[", modifiers: .command)
    static let nextShortcut = KeyboardShortcut("]", modifiers: .command)

    var body: some View {
        SheetScaffold("Transfer to Google Authenticator",
                      footer: .secrets(gate.state, close: { dismiss() }, retry: { Task { await showCodes() } })) {
            if gate.isOpen, batches.isLoaded {
                codes
            } else if case .failed(let text) = gate.state {
                ErrorLine(text).fixedSize(horizontal: false, vertical: true)
            } else if gate.state == .checking {
                Text("Confirm it’s you to show the codes.")
                    .font(Typo.label(12)).foregroundStyle(Palette.textSecondary)
            }
        } leading: {
            if gate.isOpen, batches.batches.count > 1 {
                Button("Previous") { batches.previous() }
                    .disabled(!batches.canGoBack)
                    .keyboardShortcut(Self.previousShortcut)
                Button("Next") { batches.next() }
                    .disabled(!batches.canGoForward)
                    .keyboardShortcut(Self.nextShortcut)
            }
        }
        .background(CaptureShield())
        .task { await showCodes() }
        .onChange(of: batches.batches) { _, _ in renderImages() }
        .onChange(of: model.isLocked) { _, locked in if locked { dismiss() } }
    }

    private func showCodes() async {
        guard await batches.open(accounts, through: gate, model: model) else { return dismiss() }
        renderImages()
    }

    @ViewBuilder private var codes: some View {
        if let batch = batches.current {
            Text("In Google Authenticator, tap Transfer accounts, then Import accounts, and scan each code.")
                .font(Typo.label(12)).foregroundStyle(Palette.textSecondary)
                .fixedSize(horizontal: false, vertical: true)
            code(batch)
            names(batch)
        } else {
            Text(Self.emptyLine(batches.skipped))
                .font(Typo.label(12)).foregroundStyle(Palette.textSecondary)
                .fixedSize(horizontal: false, vertical: true)
        }
        if !batches.skipped.isEmpty { ExportSkipList(skipped: batches.skipped, maxHeight: 96) }
    }

    static func emptyLine(_ skipped: [ExportSkip]) -> String {
        skipped.isEmpty || skipped.contains(where: \.isUnknownType)
            ? "No accounts to transfer." : "Google Authenticator can’t store any of these accounts."
    }

    private func renderImages() {
        guard gate.isOpen else { return }
        var made: [String: NSImage] = [:]
        for batch in batches.batches { made[batch.uri] = images[batch.uri] ?? QRImage.generate(from: batch.uri) }
        images = made
    }

    private func code(_ batch: TransferBatch) -> some View {
        VStack(spacing: 8) {
            Group {
                if let rendered = images[batch.uri] {
                    Image(nsImage: rendered).interpolation(.none).resizable()
                } else {
                    Color.white
                }
            }
            .frame(width: 240, height: 240)
            .padding(10)
            .background(.white, in: RoundedRectangle(cornerRadius: 8))
            .accessibilityLabel("QR code \(batch.index + 1) of \(batch.count)")
            Text("\(batch.index + 1) of \(batch.count)")
                .font(Typo.label(12, .medium)).foregroundStyle(Palette.textSecondary)
                .accessibilityHidden(true)
        }
        .frame(maxWidth: .infinity)
    }

    private func names(_ batch: TransferBatch) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            SectionLabel(batch.names.count == 1 ? "1 account" : "\(batch.names.count) accounts")
            WholeRowScroll(maxHeight: 96, spacing: 3, count: batch.names.count) { i in
                Text(batch.names[i]).font(Typo.label(12)).foregroundStyle(Palette.textPrimary)
                    .lineLimit(1).truncationMode(.middle)
            }
            .padding(.horizontal, 4)
        }
    }
}

/// Accounts an export left out, or wrote without a field, with the reason.
struct ExportSkipList: View {
    let skipped: [ExportSkip]
    var maxHeight: CGFloat = 120

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            SectionLabel("Left out")
            WholeRowScroll(maxHeight: maxHeight, spacing: 6, count: skipped.count) { i in
                VStack(alignment: .leading, spacing: 1) {
                    Text(skipped[i].label).font(Typo.label(12, .medium)).foregroundStyle(Palette.textPrimary)
                        .lineLimit(1).truncationMode(.middle)
                    Text(skipped[i].reason).font(Typo.label(11)).foregroundStyle(Palette.textSecondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
                .accessibilityElement(children: .combine)
            }
            .padding(.horizontal, 11).padding(.vertical, 9)
            .background(Palette.surfaceHi, in: RoundedRectangle(cornerRadius: 9))
            .overlay(RoundedRectangle(cornerRadius: 9).stroke(Palette.border, lineWidth: 1))
        }
    }
}

/// A scroll view as tall as its content, up to `maxHeight`.
struct CappedScroll<Content: View>: View {
    let maxHeight: CGFloat
    @ViewBuilder let content: Content
    @State private var contentHeight: CGFloat?

    var body: some View {
        ScrollView {
            content.onGeometryChange(for: CGFloat.self) { $0.size.height } action: { contentHeight = $0 }
        }
        .scrollBounceBehavior(.basedOnSize)
        .frame(height: min(contentHeight ?? maxHeight, maxHeight))
    }
}

/// A scroll view as tall as its rows, up to `maxHeight`, cut after the last row that fits whole.
struct WholeRowScroll<Row: View>: View {
    let maxHeight: CGFloat
    var spacing: CGFloat
    let count: Int
    @ViewBuilder let row: (Int) -> Row
    @State private var heights: [Int: CGFloat] = [:]

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: spacing) {
                ForEach(0..<count, id: \.self) { i in
                    row(i).onGeometryChange(for: CGFloat.self) { $0.size.height } action: { heights[i] = $0 }
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .scrollBounceBehavior(.basedOnSize)
        .frame(height: Self.height(rows: (0..<count).map { heights[$0] }, spacing: spacing, maxHeight: maxHeight))
    }

    /// The rows' total height up to the first row that would pass `maxHeight`; `maxHeight` until each
    /// counted row is measured, or when the first row alone is taller.
    static func height(rows: [CGFloat?], spacing: CGFloat, maxHeight: CGFloat) -> CGFloat {
        var total: CGFloat = 0
        for (i, row) in rows.enumerated() {
            guard let row else { return maxHeight }
            let next = total + (i == 0 ? 0 : spacing) + row
            if next > maxHeight { return i == 0 ? maxHeight : total }
            total = next
        }
        return total
    }
}
