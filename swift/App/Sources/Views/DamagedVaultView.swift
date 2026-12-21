import AppKit
import SwiftUI

struct AppStoreOpener {
    var open: @MainActor (URL) -> Void = { url in _ = NSWorkspace.shared.open(url) }

    @MainActor
    func openTesseraPage() { open(UserMessage.appStoreURL) }
}

/// The screen for a vault Tessera can't open: its file is damaged, a newer
/// Tessera saved it, or no key on this Mac opens it. It offers the copies
/// Tessera kept, the App Store for a newer vault, another vault file and,
/// when given, a reset.
struct DamagedVaultView: View {
    enum Cause: Equatable {
        /// The file doesn't read, or its accounts don't open.
        case damaged
        /// No key on this Mac opens the vault.
        case keyNotHere
        /// A newer Tessera saved the file; it may be healthy, so a restore keeps it.
        case newerFormat
    }

    struct Option: Equatable, Identifiable {
        let copy: VaultCopy
        let title: String
        var id: VaultCopy { copy }
    }

    enum Action: Equatable, Identifiable {
        case restore(Option)
        case openAppStore
        case openAnother

        var id: String {
            switch self {
            case .restore(let option): return "restore-\(option.copy)"
            case .openAppStore: return "open-app-store"
            case .openAnother: return "open-another"
            }
        }

        var title: String {
            switch self {
            case .restore(let option): return option.title
            case .openAppStore: return UserMessage.openAppStore
            case .openAnother: return "Open Another Vault File…"
            }
        }
    }

    var cause: Cause = .damaged
    let info: DamagedVaultInfo
    let displayPath: (URL) -> String
    var problem: String?
    let restore: @MainActor (VaultCopy) async -> String?
    let openAnother: @MainActor () -> String?
    var reset: (@MainActor () -> Void)?
    var appStore = AppStoreOpener()
    @State private var isRestoring = false
    @State private var message: String?

    static func options(for info: DamagedVaultInfo) -> [Option] {
        info.copies.map { copy in
            Option(copy: copy, title: copy == .backup ? "Restore Previous Version"
                                                      : "Restore Copy from Before the Key Change")
        }
    }

    /// The actions in the order shown; the first is the primary one. A
    /// damaged file leads with the copy saved before it, a vault without a
    /// key here with another vault file, a newer vault with the App Store.
    static func actions(for cause: Cause, info: DamagedVaultInfo) -> [Action] {
        let restores = options(for: info).map(Action.restore)
        switch cause {
        case .damaged: return restores + [.openAnother]
        case .keyNotHere: return [.openAnother] + restores
        case .newerFormat: return [.openAppStore] + restores + [.openAnother]
        }
    }

    static func title(for cause: Cause) -> String {
        switch cause {
        case .damaged: return "Can’t read your vault"
        case .keyNotHere: return "Can’t open this vault"
        case .newerFormat: return "Update Tessera to open this vault"
        }
    }

    static func detail(for cause: Cause, path: String) -> String {
        switch cause {
        case .damaged:
            return "\(path) is damaged."
        case .keyNotHere:
            return "The key for \(path) isn’t on this Mac, so its accounts can’t be decrypted. After a reset, you can restore an encrypted backup from Settings > Backup."
        case .newerFormat:
            return "\(path) was saved by a newer version of Tessera."
        }
    }

    var body: some View {
        let actions = Self.actions(for: cause, info: info)
        VStack(spacing: 16) {
            Spacer()
            MosaicMark(side: 50)
            Text(Self.title(for: cause)).font(Typo.display(20)).foregroundStyle(Palette.textPrimary)
            Text(Self.detail(for: cause, path: displayPath(info.vault)))
                .multilineTextAlignment(.center).font(Typo.label(13)).foregroundStyle(Palette.textSecondary)
                .frame(maxWidth: 380)
            ReservedErrorLine(text: message ?? problem)
            if let first = actions.first {
                PrimaryButton(first.title, enabled: !isRestoring) { run(first) }.frame(maxWidth: 260)
            }
            ForEach(actions.dropFirst()) { action in
                secondaryButton(action.title, color: Palette.accentInk) { run(action) }
            }
            if let reset { secondaryButton("Reset Tessera…", color: Palette.textSecondary, action: reset) }
            Spacer()
        }
        .padding(32)
    }

    private func secondaryButton(_ title: String, color: Color, action: @escaping () -> Void) -> some View {
        Button(title, action: action)
            .buttonStyle(.plain).font(Typo.label(12)).foregroundStyle(color)
            .disabled(isRestoring)
    }

    func run(_ action: Action) {
        switch action {
        case .restore(let option): start(option.copy)
        case .openAppStore: appStore.openTesseraPage()
        case .openAnother: message = openAnother()
        }
    }

    private func start(_ copy: VaultCopy) {
        isRestoring = true
        message = nil
        Task {
            message = await restore(copy)
            isRestoring = false
        }
    }
}
