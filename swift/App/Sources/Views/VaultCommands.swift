import AppKit
import SwiftUI
import TesseraCore

enum VaultAction: Equatable {
    case add, scan, importFiles, exportBackup, restoreBackup, exportAccounts, mergeVault, find
    case copy, advance, edit, togglePin, showQR, copySetupLink, copySetupKey, moveToTrash
    case moveToFolder(String), newFolder, removeFromFolder
    case addTag(String), newTag, removeTag(String)
    case restore, deletePermanently, emptyTrash
    case moveUp, moveDown, sortAutomatically

    var targetsAccounts: Bool {
        switch self {
        case .add, .scan, .importFiles, .exportBackup, .restoreBackup, .exportAccounts, .mergeVault, .find,
             .emptyTrash, .sortAutomatically:
            return false
        default: return true
        }
    }
}

struct VaultMenuContext {
    var selected: [Account]
    var folders: [String]
    var tags: [String]
    var scope: VaultScope
    var searchFocused: Bool
    var trashCount: Int
    var reorderable: Bool
    var hasManualOrder: Bool
    var hasAccounts: Bool
    var perform: (VaultAction) -> Void
}

struct VaultMenuKey: FocusedValueKey {
    typealias Value = VaultMenuContext
}

extension FocusedValues {
    var vaultMenu: VaultMenuContext? {
        get { self[VaultMenuKey.self] }
        set { self[VaultMenuKey.self] = newValue }
    }
}

struct AccountMenuState: Equatable {
    let targets: [Account]
    var inTrash = false
    var searchFocused = false
    var canReorder = false
    var readOnly = false

    var single: Account? { targets.count == 1 ? targets.first : nil }
    var isEmpty: Bool { targets.isEmpty }
    /// Move to Trash and Delete Permanently… leave Command-Delete to the search field while it has focus.
    var canDelete: Bool { !isEmpty && !searchFocused }
    var canMove: Bool { canReorder && !isEmpty && !inTrash }

    /// The Trash offers only Restore and Delete Permanently…; live lists offer neither.
    func offers(_ action: VaultAction) -> Bool {
        guard action.targetsAccounts else { return true }
        switch action {
        case .restore, .deletePermanently: return inTrash
        case .showQR, .copySetupLink, .copySetupKey: return !inTrash && offersSetupSecret
        default: return !inTrash
        }
    }
    var pins: Bool { targets.isEmpty || targets.contains { !$0.pinned } }
    var pinTitle: String { pins ? "Pin" : "Unpin" }
    var pinSymbol: String { pins ? "star" : "star.slash" }
    var editTitle: String { readOnly ? "Show Details…" : "Edit…" }
    var editSymbol: String { readOnly ? "info.circle" : "pencil" }
    var canAdvance: Bool { single?.type == .hotp }
    var offersCopy: Bool { single.map { RowCode($0).hasCode } ?? true }
    var offersSetupSecret: Bool { single.map { RowCode($0).hasCode } ?? false }
    var ids: Set<String> { Set(targets.map(\.id)) }
    var exportIDs: Set<String> { targets.count > 1 && !inTrash ? ids : [] }

    var sharedFolder: String? {
        let folders = Set(targets.map(\.folder))
        return folders.count == 1 ? folders.first : nil
    }

    var removeFromFolderTitle: String {
        if let f = sharedFolder, !f.isEmpty { return "Remove from \(f)" }
        return "Remove from Folder"
    }

    var hasFolder: Bool { targets.contains { !$0.folder.isEmpty } }

    var removableTags: [String] { VaultList.tags(in: targets) }

    func hasTagOnAll(_ tag: String) -> Bool {
        !targets.isEmpty && targets.allSatisfy { $0.tags.contains(tag) }
    }

    func copyTarget(listFocused: Bool) -> Account? {
        guard listFocused, !searchFocused, !inTrash, let account = single, RowCode(account).hasCode else { return nil }
        return account
    }
}

struct RowAction: Equatable, Identifiable {
    let title: String
    let action: VaultAction
    let followsSelection: Bool

    var id: String { title }

    static func live(pinned: Bool, reorderable: Bool, readOnly: Bool = false, hasCode: Bool = true) -> [RowAction] {
        var actions = [
            RowAction(title: pinned ? "Unpin" : "Pin", action: .togglePin, followsSelection: false),
            RowAction(title: readOnly ? "Show Details" : "Edit", action: .edit, followsSelection: false),
        ]
        if hasCode { actions.append(RowAction(title: "Show QR Code", action: .showQR, followsSelection: false)) }
        actions += [
            RowAction(title: UserMessage.moveToTrash, action: .moveToTrash, followsSelection: true),
        ]
        if reorderable {
            actions += [RowAction(title: "Move Up", action: .moveUp, followsSelection: true),
                        RowAction(title: "Move Down", action: .moveDown, followsSelection: true)]
        }
        return actions
    }

    static let trash = [
        RowAction(title: "Restore", action: .restore, followsSelection: true),
        RowAction(title: "Delete Permanently", action: .deletePermanently, followsSelection: true),
    ]
}

struct AccountActionsMenu: View {
    let state: AccountMenuState
    let folders: [String]
    let tags: [String]
    var inMenuBar = false
    let perform: (VaultAction) -> Void

    private var deleteShortcut: KeyboardShortcut? {
        inMenuBar ? KeyboardShortcut(.delete, modifiers: .command) : nil
    }

    var body: some View {
        if state.inTrash { trashItems } else { liveItems }
    }

    @ViewBuilder private var trashItems: some View {
        Button("Restore", systemImage: "arrow.up.bin") { perform(.restore) }
            .disabled(state.isEmpty)
        Button("Delete Permanently…", systemImage: "xmark.bin", role: .destructive) { perform(.deletePermanently) }
            .keyboardShortcut(deleteShortcut)
            .disabled(!state.canDelete)
    }

    @ViewBuilder private var liveItems: some View {
        if state.offersCopy {
            Button("Copy Code", systemImage: "doc.on.doc") { perform(.copy) }
                .disabled(state.single == nil)
        }
        if inMenuBar || state.canAdvance {
            Button("Advance Counter", systemImage: "forward") { perform(.advance) }
                .disabled(!state.canAdvance)
        }
        Button(state.editTitle, systemImage: state.editSymbol) { perform(.edit) }
            .keyboardShortcut(inMenuBar ? KeyboardShortcut("e") : nil)
            .disabled(state.single == nil)
        Button(state.pinTitle, systemImage: state.pinSymbol) { perform(.togglePin) }
            .keyboardShortcut(inMenuBar ? KeyboardShortcut("p", modifiers: [.command, .shift]) : nil)
            .disabled(state.isEmpty)
        Menu {
            Button("Copy Setup Link", systemImage: "link") { perform(.copySetupLink) }
            Button("Copy Setup Key", systemImage: "key") { perform(.copySetupKey) }
            Button("Show QR Code", systemImage: "qrcode") { perform(.showQR) }
        } label: {
            Label("Setup Secret", systemImage: "qrcode.viewfinder")
        }
        .disabled(!state.offersSetupSecret)
        Divider()
        Menu {
            ForEach(folders, id: \.self) { f in
                Button { perform(.moveToFolder(f)) } label: {
                    if state.sharedFolder == f { Label(f, systemImage: "checkmark") } else { Text(f) }
                }
            }
            if !folders.isEmpty { Divider() }
            Button("New Folder…") { perform(.newFolder) }
            if state.hasFolder {
                Divider()
                Button(state.removeFromFolderTitle) { perform(.removeFromFolder) }
            }
        } label: {
            Label("Move to Folder", systemImage: "folder")
        }
        .disabled(state.isEmpty)
        Menu {
            ForEach(tags, id: \.self) { t in
                Button { perform(.addTag(t)) } label: {
                    if state.hasTagOnAll(t) { Label("#\(t)", systemImage: "checkmark") } else { Text("#\(t)") }
                }
            }
            if !tags.isEmpty { Divider() }
            Button("New Tag…") { perform(.newTag) }
        } label: {
            Label("Add Tag", systemImage: "tag")
        }
        .disabled(state.isEmpty)
        Menu {
            ForEach(state.removableTags, id: \.self) { t in
                Button("#\(t)") { perform(.removeTag(t)) }
            }
        } label: {
            Label("Remove Tag", systemImage: "tag.slash")
        }
        .disabled(state.removableTags.isEmpty)
        if inMenuBar {
            Divider()
            Button("Move Up", systemImage: "arrow.up") { perform(.moveUp) }
                .keyboardShortcut(.upArrow, modifiers: [.command, .option])
                .disabled(!state.canMove)
            Button("Move Down", systemImage: "arrow.down") { perform(.moveDown) }
                .keyboardShortcut(.downArrow, modifiers: [.command, .option])
                .disabled(!state.canMove)
        }
        Divider()
        Button(UserMessage.moveToTrash, systemImage: "trash", role: .destructive) { perform(.moveToTrash) }
            .keyboardShortcut(deleteShortcut)
            .disabled(!state.canDelete)
    }
}

struct VaultCommands: Commands {
    @ObservedObject var model: AppModel
    @FocusedValue(\.vaultMenu) private var menu
    @AppStorage(AppModel.compactPrefKey) private var compact = false
    @AppStorage(AppModel.hideCodesPrefKey) private var hideCodes = false
    @AppStorage(AppModel.listSortPrefKey) private var listSort: ListSort = .standard

    static let helpURL = URL(string: "https://tessera.ibrahemid.com/support")

    var body: some Commands {
        CommandGroup(replacing: .newItem) {
            Button("Add Account…") { menu?.perform(.add) }
                .keyboardShortcut("n")
                .disabled(menu == nil)
            Button("Scan Screen for QR Code") { menu?.perform(.scan) }
                .keyboardShortcut("n", modifiers: [.command, .shift])
                .disabled(menu == nil)
            Button("Import from Files…") { menu?.perform(.importFiles) }
                .keyboardShortcut("i", modifiers: [.command, .shift])
                .disabled(menu == nil)
            Divider()
            Button("Export Encrypted Backup…") { menu?.perform(.exportBackup) }
                .keyboardShortcut("e", modifiers: [.command, .shift])
                .disabled(menu == nil)
            Button("Restore from Backup…") { menu?.perform(.restoreBackup) }
                .disabled(menu == nil)
            Button("Export Accounts…") { menu?.perform(.exportAccounts) }
                .disabled(!(menu?.hasAccounts ?? false))
            Button("Merge with Vault File…") { menu?.perform(.mergeVault) }
                .disabled(menu == nil)
            Divider()
            Button("Lock Vault") { model.lock(reason: .manual) }
                .keyboardShortcut("l", modifiers: [.command, .shift])
                .disabled(model.isLocked || !model.vaultExists)
        }
        CommandGroup(after: .textEditing) {
            Button("Find…") { menu?.perform(.find) }
                .keyboardShortcut("f")
                .disabled(menu == nil)
        }
        CommandGroup(before: .toolbar) {
            Toggle("Window Layout", isOn: Binding(get: { !compact }, set: { if $0 { compact = false } }))
                .keyboardShortcut("1")
            Toggle("Compact Layout", isOn: Binding(get: { compact }, set: { if $0 { compact = true } }))
                .keyboardShortcut("2")
            Divider()
            Toggle("Hide Codes", isOn: $hideCodes)
                .keyboardShortcut("h", modifiers: [.command, .shift])
            Divider()
            Picker("Sort By", selection: $listSort) {
                ForEach(ListSort.allCases, id: \.self) { sort in
                    Text(sort.title(hasManualOrder: model.hasManualOrder)).tag(sort)
                }
            }
            Button("Sort Automatically") { menu?.perform(.sortAutomatically) }
                .disabled(!(menu?.hasManualOrder ?? false) || !listSort.allowsReorder)
            Divider()
        }
        CommandMenu("Account") {
            AccountActionsMenu(state: AccountMenuState(targets: menu?.selected ?? [],
                                                       inTrash: menu?.scope == .trash,
                                                       searchFocused: menu?.searchFocused ?? false,
                                                       canReorder: menu?.reorderable ?? false,
                                                       readOnly: model.hasUnrecognizedAccount),
                               folders: menu?.folders ?? [],
                               tags: menu?.tags ?? [],
                               inMenuBar: true) { menu?.perform($0) }
            if menu?.scope == .trash {
                Divider()
                Button("Empty Trash…") { menu?.perform(.emptyTrash) }
                    .disabled((menu?.trashCount ?? 0) == 0)
            }
        }
        CommandGroup(replacing: .help) {
            Button("Tessera Help") {
                if let url = Self.helpURL { NSWorkspace.shared.open(url) }
            }
        }
    }
}
