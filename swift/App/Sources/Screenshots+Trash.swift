import SwiftUI
import TesseraCore

#if DEBUG
extension Screenshots {
    static var trashShots: [Shot] {
        [
            Shot(screen: "trash", variant: "list", size: mainSize, chrome: .window,
                 setUp: fillTrash, view: vault(VaultPreset(scope: .trash))),
            Shot(screen: "trash", variant: "empty", size: mainSize, chrome: .window,
                 view: vault(VaultPreset(scope: .trash))),
            Shot(screen: "trash", variant: "selected", size: mainSize, chrome: .window,
                 setUp: fillTrash, view: vault(VaultPreset(scope: .trash, selected: ["3", "4"]))),
            Shot(screen: "trash", variant: "contrast", size: mainSize, chrome: .window, highContrast: true,
                 setUp: fillTrash, view: vault(VaultPreset(scope: .trash, selected: ["3", "4"]))),
            Shot(screen: "trash", variant: "compact", size: compactSize, chrome: .window, compact: true,
                 setUp: fillTrash, view: vault(VaultPreset(scope: .trash, selected: ["4"]))),
            Shot(screen: "trash", variant: "narrow", size: narrowSize, chrome: .window, compact: true,
                 setUp: fillTrash, view: vault(VaultPreset(scope: .trash))),
            Shot(screen: "trash", variant: "pillcount", size: compactSize, chrome: .window, compact: true,
                 setUp: fillTrash, view: vault(VaultPreset())),
            Shot(screen: "trash", variant: "sidebar", size: mainSize, chrome: .window,
                 setUp: fillTrash, view: vault(VaultPreset())),
            Shot(screen: "trash", variant: "undo", size: mainSize, chrome: .window,
                 setUp: trashOne, view: vault(VaultPreset())),
            Shot(screen: "trash", variant: "undocompact", size: compactSize, chrome: .window, compact: true,
                 setUp: trashOne, view: vault(VaultPreset())),
        ]
    }

    private static let trashedAgo: [String: Int64] = ["3": 2 * 3_600, "4": 26 * 3_600, "6": 12 * 86_400]

    private static func fillTrash(_ model: AppModel) {
        let now = Int64(frozenNow.timeIntervalSince1970)
        for i in model.vaultAccounts.indices {
            guard let ago = trashedAgo[model.vaultAccounts[i].id] else { continue }
            model.vaultAccounts[i].deletedAt = now - ago
            model.vaultAccounts[i].updatedAt = now - ago
        }
    }

    private static func trashOne(_ model: AppModel) {
        let now = Int64(frozenNow.timeIntervalSince1970)
        guard let i = model.vaultAccounts.firstIndex(where: { $0.id == "3" }) else { return }
        model.vaultAccounts[i].deletedAt = now
        model.vaultAccounts[i].updatedAt = now
        let text = UserMessage.movedToTrash(model.vaultAccounts[i].displayName)
        model.present(.undoable(text, NoticeAction(title: UserMessage.undoButton) {}))
    }
}
#endif
