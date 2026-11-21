import AppKit
import SwiftUI
import TesseraCore

#if DEBUG
extension Screenshots {
    static var vaultShots: [Shot] {
        let lastSeconds = Date(timeIntervalSince1970: 1_800_000_027)
        let longFailure = UserMessage.text(for: CocoaError(.fileWriteOutOfSpace), context: .export,
                                           url: URL(fileURLWithPath: "/Users/demo/Documents/shared-work-accounts-backup.json"))
        return [
            Shot(screen: "vault", variant: "selected", size: mainSize, chrome: .window,
                 view: vault(VaultPreset(selected: ["3"]))),
            Shot(screen: "vault", variant: "hover", size: mainSize, chrome: .window,
                 view: vault(VaultPreset(hoverID: "7"))),
            Shot(screen: "vault", variant: "multiselect", size: mainSize, chrome: .window,
                 setUp: { $0.present(.info("Pinned 3 accounts")) },
                 view: vault(VaultPreset(selected: ["3", "4", "5"]))),
            Shot(screen: "vault", variant: "hidden", size: mainSize, chrome: .window,
                 view: vault(VaultPreset(hideCodes: true))),
            Shot(screen: "vault", variant: "hiddenreveal", size: mainSize, chrome: .window,
                 view: vault(VaultPreset(selected: ["3"], hoverID: "1", hideCodes: true))),
            Shot(screen: "vault", variant: "lastseconds", size: mainSize, chrome: .window,
                 setUp: { m in
                     m.ticker.freeze(at: lastSeconds)
                     m.present(.info("Copied the next code for Google"))
                 },
                 view: vault(VaultPreset(copiedID: "3", copiedNext: true))),
            Shot(screen: "vault", variant: "tags", size: mainSize, chrome: .window,
                 setUp: addTags, view: vault(VaultPreset(selected: ["1"]))),
            Shot(screen: "vault", variant: "search", size: mainSize, chrome: .window,
                 setUp: addTags, view: vault(VaultPreset(query: "dev"))),
            Shot(screen: "vault", variant: "sidebar", size: mainSize, chrome: .window,
                 setUp: addFolders, view: vault(VaultPreset(scope: .folder("Home")))),
            Shot(screen: "vault", variant: "narrow", size: narrowSize, chrome: .window, compact: true,
                 setUp: addTags, view: vault(VaultPreset(selected: ["3"]))),
            Shot(screen: "vault", variant: "narrowbulk", size: narrowSize, chrome: .window, compact: true,
                 view: vault(VaultPreset(selected: ["1", "2"]))),
            Shot(screen: "vault", variant: "compactbulk", size: compactSize, chrome: .window, compact: true,
                 setUp: addTags, view: vault(VaultPreset(selected: ["3", "4"], hideCodes: true))),
            Shot(screen: "vault", variant: "contrastselected", size: mainSize, chrome: .window, highContrast: true,
                 view: vault(VaultPreset(selected: ["3", "5"]))),
            Shot(screen: "vault", variant: "contrasthidden", size: mainSize, chrome: .window, highContrast: true,
                 view: vault(VaultPreset(selected: ["3"], hideCodes: true))),
            Shot(screen: "vault", variant: "selectedtight", size: tightSize, chrome: .window,
                 setUp: addTags, view: vault(VaultPreset(selected: ["3"]))),
            Shot(screen: "vault", variant: "selectedcompact", size: compactSize, chrome: .window, compact: true,
                 setUp: addTags, view: vault(VaultPreset(selected: ["3"]))),
            Shot(screen: "vault", variant: "lastsecondsselected", size: mainSize, chrome: .window,
                 setUp: { $0.ticker.freeze(at: lastSeconds) },
                 view: vault(VaultPreset(selected: ["3"]))),
            Shot(screen: "vault", variant: "lastsecondsnarrow", size: narrowSize, chrome: .window, compact: true,
                 setUp: { $0.ticker.freeze(at: lastSeconds) },
                 view: vault(VaultPreset(selected: ["3"]))),
            Shot(screen: "vault", variant: "manualorder", size: mainSize, chrome: .window,
                 setUp: applyManualOrder, view: vault(VaultPreset(selected: ["5"]))),
            Shot(screen: "vault", variant: "manualordercompact", size: compactSize, chrome: .window, compact: true,
                 setUp: applyManualOrder, view: vault(VaultPreset())),
            Shot(screen: "vault", variant: "copied", size: mainSize, chrome: .window,
                 view: vault(VaultPreset(selected: ["3"], copiedID: "3"))),
            Shot(screen: "vault", variant: "copiedcompact", size: compactSize, chrome: .window, compact: true,
                 view: vault(VaultPreset(selected: ["3"], copiedID: "3"))),
            Shot(screen: "vault", variant: "copiednextcompact", size: compactSize, chrome: .window, compact: true,
                 setUp: { $0.ticker.freeze(at: lastSeconds) },
                 view: vault(VaultPreset(copiedID: "3", copiedNext: true))),
            Shot(screen: "vault", variant: "longnames", size: tightSize, chrome: .window,
                 setUp: addNotesAndTags, view: vault(VaultPreset(selected: ["7"]))),
            Shot(screen: "vault", variant: "longnamescompact", size: compactSize, chrome: .window, compact: true,
                 setUp: addNotesAndTags, view: vault(VaultPreset(selected: ["7"]))),
            Shot(screen: "vault", variant: "longnamesnarrow", size: narrowSize, chrome: .window, compact: true,
                 setUp: addNotesAndTags, view: vault(VaultPreset(selected: ["7"]))),
            Shot(screen: "vault", variant: "tagscope", size: mainSize, chrome: .window,
                 setUp: addTags, view: vault(VaultPreset(scope: .tag("dev")))),
            Shot(screen: "vault", variant: "tagscopeempty", size: mainSize, chrome: .window,
                 setUp: addTags, view: vault(VaultPreset(scope: .tag("dev"), query: "zzz"))),
            Shot(screen: "vault", variant: "tagscopecompact", size: compactSize, chrome: .window, compact: true,
                 setUp: addTags, view: vault(VaultPreset(scope: .tag("dev")))),
            Shot(screen: "vault", variant: "unknownseveral", size: mainSize, chrome: .window,
                 setUp: addUnknownTypes, view: vault(VaultPreset())),
            Shot(screen: "vault", variant: "unknownseveralnarrow", size: narrowSize, chrome: .window, compact: true,
                 setUp: addUnknownTypes, view: vault(VaultPreset())),
            Shot(screen: "notice", variant: "longscrolled", size: mainSize, chrome: .window,
                 setUp: { m in
                     addAccounts(m)
                     m.present(.failure(longFailure))
                 },
                 afterAppear: scrollListsToEnd,
                 view: vault(VaultPreset())),
            Shot(screen: "notice", variant: "longnarrow", size: narrowSize, chrome: .window, compact: true,
                 setUp: { m in
                     addAccounts(m)
                     m.present(.failure(longFailure))
                 },
                 afterAppear: scrollListsToEnd,
                 view: vault(VaultPreset())),
            Shot(screen: "notice", variant: "longbulk", size: compactSize, chrome: .window, compact: true,
                 setUp: { m in
                     addAccounts(m)
                     m.present(.failure(longFailure))
                 },
                 afterAppear: scrollListsToEnd,
                 view: vault(VaultPreset(selected: ["11", "12"]))),
        ]
    }

    static func vault(_ preset: VaultPreset) -> () -> AnyView {
        {
            AnyView(
                ZStack {
                    Palette.background.ignoresSafeArea()
                    VaultView(preset: preset)
                }
                .tint(Palette.accent)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            )
        }
    }

    private static func applyManualOrder(_ model: AppModel) {
        let positions = ["2": 1, "1": 2, "7": 3, "5": 4, "4": 5, "3": 6, "6": 7]
        for i in model.vaultAccounts.indices {
            model.vaultAccounts[i].order = positions[model.vaultAccounts[i].id] ?? 0
        }
    }

    private static func addUnknownTypes(_ model: AppModel) {
        let unknown = [("u1", "Okta", "you@example.com"), ("u2", "Duo", "admin"), ("u3", "Yubico", "key")]
        model.vaultAccounts += unknown.map { id, issuer, name in
            Account(id: id, type: .unrecognized("push"), issuer: issuer, account: name,
                    secret: Data("unknownsecret0000000".utf8))
        }
    }

    private static func addTags(_ model: AppModel) {
        let tags: [String: [String]] = ["1": ["dev", "oss"], "2": ["dns"], "3": ["personal"], "7": ["bank", "family"]]
        for i in model.vaultAccounts.indices {
            if let t = tags[model.vaultAccounts[i].id] { model.vaultAccounts[i].tags = t }
        }
    }

    private static func addNotesAndTags(_ model: AppModel) {
        addTags(model)
        let notes = ["7": "Card ending 4410", "3": "Recovery codes in the safe", "1": "Work laptop only"]
        for i in model.vaultAccounts.indices {
            if let note = notes[model.vaultAccounts[i].id] { model.vaultAccounts[i].note = note }
        }
    }

    private static func addAccounts(_ model: AppModel) {
        let extra = [("Dropbox", "you@example.com"), ("Fastmail", "you@example.com"), ("Linear", "demo"),
                     ("Notion", "you@example.com"), ("Slack", "demo-team"), ("Stripe", "billing@example.com")]
        var accounts = model.vaultAccounts
        for (index, entry) in extra.enumerated() {
            accounts.append(Account(id: "\(index + 7)", type: .totp, issuer: entry.0, account: entry.1,
                                    secret: Data("demosecret\(index)0000000000".utf8)))
        }
        _ = Handles.assign(&accounts)
        model.vaultAccounts = accounts
    }

    // The shared scroll-to-bottom step stops short of a list's bottom content inset.
    private static func scrollListsToEnd(_: AppModel) {
        for window in NSApp.windows where window.isVisible {
            guard let root = window.contentView else { continue }
            for scroll in scrollViews(in: root) where scroll.contentInsets.bottom > 0 {
                guard let doc = scroll.documentView, doc.isFlipped else { continue }
                let clip = scroll.contentView
                let end = clip.constrainBoundsRect(NSRect(origin: NSPoint(x: 0, y: doc.frame.height),
                                                          size: clip.bounds.size))
                clip.scroll(to: end.origin)
                scroll.reflectScrolledClipView(clip)
            }
        }
    }

    private static func scrollViews(in view: NSView) -> [NSScrollView] {
        let own = (view as? NSScrollView).map { [$0] } ?? []
        return own + view.subviews.flatMap { scrollViews(in: $0) }
    }

    private static func addFolders(_ model: AppModel) {
        for i in model.vaultAccounts.indices where ["3", "4", "7"].contains(model.vaultAccounts[i].id) {
            model.vaultAccounts[i].folder = "Home"
        }
    }
}
#endif
