import SwiftUI
import AppKit
import UniformTypeIdentifiers
import TesseraCore

struct QRExportView: View {
    @EnvironmentObject var model: AppModel
    @Environment(\.dismiss) var dismiss
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    let account: Account
    private enum Field { case secret, link }
    @State private var copied: Field?
    @State private var hasCopied = false
    // The account is fixed for the sheet's lifetime, but body re-evaluates every
    // second with the ticking model — render the QR once, not per tick.
    @State private var qrImage: NSImage?
    @State private var saveError: String?
    @State private var copyError: String?
    @StateObject private var gate: SecretGate

    init(account: Account) {
        self.account = account
        _gate = StateObject(wrappedValue: SecretGate(.setupKey))
    }

    #if DEBUG
    init(account: Account, copiedSecret: Bool, gate state: SecretGate.State = .open) {
        self.account = account
        _copied = State(initialValue: copiedSecret ? .secret : nil)
        _hasCopied = State(initialValue: copiedSecret)
        _gate = StateObject(wrappedValue: SecretGate(.setupKey, fixed: state))
    }
    #endif

    private var name: String { account.displayName }

    var body: some View {
        SheetScaffold(name, footer: .secrets(gate.state, close: { dismiss() }, retry: { Task { await showSecrets() } })) {
            Text("Move this account to another app").font(Typo.label(12)).foregroundStyle(Palette.textSecondary)
            if gate.isOpen {
                secrets
            } else if case .failed(let text) = gate.state {
                ErrorLine(text).fixedSize(horizontal: false, vertical: true)
            }
        } leading: {
            if gate.isOpen, let img = qrImage {
                Button("Save Image…") { save(img) }.buttonStyle(.bordered)
            }
        }
        .background(CaptureShield())
        .task { await showSecrets() }
    }

    private func showSecrets() async {
        guard await gate.open(with: model) else { return dismiss() }
        if gate.isOpen, qrImage == nil, let link = model.otpauthURI(for: account) {
            qrImage = QRImage.generate(from: link)
        }
    }

    @ViewBuilder private var secrets: some View {
        // Export copies the SECRET / setup link (for migration), not the
        // rotating code — copying the code here would be useless.
        if let key = model.secretBase32(for: account) {
            copyButton("Copy Setup Key", field: .secret, value: key)
        } else {
            ErrorLine(UserMessage.unknownTypeLeftOut).fixedSize(horizontal: false, vertical: true)
        }
        if let link = model.otpauthURI(for: account) { copyButton("Copy Setup Link", field: .link, value: link) }
        if let e = copyError { ErrorLine(e) }
        if hasCopied {
            Text("The clipboard clears \(Int(AppModel.pasteboardExpiry)) seconds after each copy.")
                .font(Typo.label(11)).foregroundStyle(Palette.textSecondary)
                .fixedSize(horizontal: false, vertical: true)
        }

        if let img = qrImage {
            VStack(spacing: 8) {
                Image(nsImage: img).interpolation(.none).resizable()
                    .frame(width: 190, height: 190)
                    .background(.white, in: RoundedRectangle(cornerRadius: 8))
                Text("Or scan this QR with another authenticator. It contains the setup key.")
                    .multilineTextAlignment(.center).font(Typo.label(11)).foregroundStyle(Palette.textSecondary)
                    .frame(maxWidth: 260)
                    .fixedSize(horizontal: false, vertical: true)
            }
            .frame(maxWidth: .infinity)
            if let e = saveError { ErrorLine(e) }
        }
    }

    private func copyButton(_ title: String, field: Field, value: String) -> some View {
        Button { copy(value, field) } label: {
            HStack(spacing: 8) {
                Image(systemName: copied == field ? "checkmark" : "doc.on.doc")
                    .font(.system(size: 12, weight: .semibold)).foregroundStyle(Palette.accentInk)
                Text(copied == field ? "Copied" : title)
                    .font(Typo.label(12, .medium)).foregroundStyle(Palette.textPrimary)
                Spacer()
            }
            .padding(.horizontal, 12).padding(.vertical, 9).frame(maxWidth: .infinity)
            .background(Palette.surfaceHi, in: RoundedRectangle(cornerRadius: 9))
            .overlay(RoundedRectangle(cornerRadius: 9).stroke(Palette.border, lineWidth: 1))
        }
        .buttonStyle(.plain)
    }

    private func copy(_ value: String, _ field: Field) {
        guard model.copyToPasteboard(value, kind: .secret) else {
            copyError = UserMessage.copyFailed
            return
        }
        copyError = nil
        withAnimation(reduceMotion ? nil : .default) { copied = field; hasCopied = true }
        Task { @MainActor in
            try? await Task.sleep(for: .seconds(1.3))
            withAnimation(reduceMotion ? nil : .default) { if copied == field { copied = nil } }
        }
    }

    private func save(_ img: NSImage) {
        let panel = NSSavePanel()
        panel.nameFieldStringValue = "\(name).png"
        panel.allowedContentTypes = [.png]
        guard panel.runModal() == .OK, let url = panel.url else { return }
        do {
            try QRImage.writePNG(img, to: url)
            saveError = nil
        } catch {
            saveError = UserMessage.text(for: error, context: .export, url: url)
        }
    }
}

extension SheetButtons {
    /// The footer of a sheet behind the owner check: Cancel while it runs, Try Again after a failure, then Done.
    static func secrets(_ state: SecretGate.State, close: @escaping () -> Void,
                        retry: @escaping () -> Void) -> SheetButtons {
        switch state {
        case .checking: .cancel(close)
        case .failed: .retry(retry, close: close)
        case .open: .done(close)
        }
    }
}
