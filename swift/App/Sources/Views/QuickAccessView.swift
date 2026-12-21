import SwiftUI
import TesseraCore

struct QuickAccessView: View {
    @EnvironmentObject var model: AppModel
    @ObservedObject var clock: QuickAccessClock
    var onClose: () -> Void
    var onOpenApp: () -> Void
    @State private var list: QuickAccessList
    @State private var copied: CopiedRow?
    @AppStorage(AppModel.hideCodesPrefKey) private var hideCodes = false
    @AppStorage(AppModel.listSortPrefKey) private var listSort: ListSort = .standard
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @FocusState private var searchFocused: Bool
    @ScaledMetric(relativeTo: .body) private var emptyIconSize: CGFloat = 22
    private let hideCodesOverride: Bool?
    #if DEBUG
    private var onListChange: (@MainActor (QuickAccessList) -> Void)?
    #endif

    static let width: CGFloat = 400
    static let listHeight: CGFloat = 340
    static let openShortcut = KeyboardShortcut("o", modifiers: .command)

    struct CopiedRow: Equatable {
        let id: String
        let next: Bool
    }

    init(clock: QuickAccessClock, onClose: @escaping () -> Void, onOpenApp: @escaping () -> Void) {
        self.clock = clock
        self.onClose = onClose
        self.onOpenApp = onOpenApp
        _list = State(initialValue: QuickAccessList())
        hideCodesOverride = nil
    }

    #if DEBUG
    init(clock: QuickAccessClock, query: String = "", cursor: String? = nil, hideCodes: Bool? = nil,
         copied: CopiedRow? = nil, onListChange: (@MainActor (QuickAccessList) -> Void)? = nil) {
        var preset = QuickAccessList()
        preset.query = query
        if let cursor { preset.point(at: cursor) }
        self.clock = clock
        onClose = {}
        onOpenApp = {}
        _list = State(initialValue: preset)
        _copied = State(initialValue: copied)
        hideCodesOverride = hideCodes
        self.onListChange = onListChange
    }
    #endif

    private var hidesCodes: Bool { hideCodesOverride ?? hideCodes }
    private var visible: [Account] { list.visible(model.accounts, sort: listSort) }

    var body: some View {
        Group {
            switch QuickAccessLockState(model) {
            case .open: openContent
            case .locked(let touchID): lockedContent(touchID: touchID)
            case .needsWindow: needsWindowContent
            }
        }
        .frame(width: Self.width)
        .background(Palette.background)
        .background(CaptureShield())
        .onExitCommand(perform: onClose)
        #if DEBUG
        .onChange(of: list, initial: true) { _, list in onListChange?(list) }
        #endif
    }

    // MARK: Open

    private var openContent: some View {
        let accounts = visible
        let order = accounts.map(\.id)
        return VStack(spacing: 0) {
            searchHeader(order: order, accounts: accounts)
                .padding(.horizontal, 12).padding(.top, 12).padding(.bottom, 8)
            Group {
                if accounts.isEmpty {
                    emptyResults
                } else {
                    rows(accounts, order: order)
                }
            }
            .frame(height: Self.listHeight)
            Divider().overlay(Palette.border)
            footer
        }
        .onAppear { DispatchQueue.main.async { searchFocused = true } }
        .onKeyPress(phases: .down) { press in
            guard !searchFocused,
                  let delta = QuickAccessList.moveDelta(key: press.key, modifiers: press.modifiers) else {
                return .ignored
            }
            list.move(by: delta, in: order)
            return .handled
        }
        .background(SearchArrowMonitor(take: moveFromSearch))
    }

    private func moveFromSearch(_ arrow: SearchArrow) -> Bool {
        guard searchFocused,
              let delta = QuickAccessList.moveDelta(key: arrow.key, modifiers: arrow.modifiers) else {
            return false
        }
        list.move(by: delta, in: visible.map(\.id))
        return true
    }

    private func searchHeader(order: [String], accounts: [Account]) -> some View {
        HStack(spacing: 8) {
            Image(systemName: "magnifyingglass")
                .font(Typo.label(13)).foregroundStyle(Palette.textFaint)
                .accessibilityHidden(true)
            TextField("Search", text: $list.query)
                .textFieldStyle(.plain).font(Typo.label(13))
                .focused($searchFocused)
                .accessibilityLabel("Search accounts")
                .accessibilityIdentifier("QuickAccessSearch")
                .onSubmit { copy(list.target(in: order), from: accounts) }
            if !list.query.isEmpty {
                Button { list.query = "" } label: {
                    Image(systemName: "xmark.circle.fill").font(Typo.label(12)).foregroundStyle(Palette.textFaint)
                        .frame(width: 24, height: 24)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel("Clear search")
                .padding(.vertical, -4)
            }
        }
        .padding(.horizontal, 11).padding(.vertical, 7)
        .background(Palette.surfaceHi, in: RoundedRectangle(cornerRadius: 9))
        .overlay(RoundedRectangle(cornerRadius: 9).stroke(searchFocused ? Palette.accent : Palette.border, lineWidth: 1))
    }

    private func rows(_ accounts: [Account], order: [String]) -> some View {
        let now = clock.now
        let template = RowLayout.nextTemplate(for: model.accounts)
        return ScrollViewReader { proxy in
            ScrollView {
                LazyVStack(spacing: 4) {
                    ForEach(accounts, id: \.id) { account in
                        let highlighted = list.isHighlighted(account.id, in: order)
                        AccountRowView(account: account,
                                       remaining: model.remaining(for: account, at: now),
                                       code: model.code(for: account, at: now),
                                       nextCode: CodeTiming.showsNext(account, at: now, selected: highlighted)
                                           ? model.nextCode(for: account, at: now) : nil,
                                       copied: copied?.id == account.id,
                                       copiedNext: copied?.id == account.id && copied?.next == true,
                                       selected: highlighted,
                                       hideCodes: hidesCodes,
                                       compact: true,
                                       reduceMotion: reduceMotion,
                                       nextTemplate: template) { _ in
                            copy(account.id, from: accounts)
                        }
                        .id(account.id)
                    }
                }
                .padding(.horizontal, 8).padding(.vertical, 4)
            }
            .onChange(of: list.cursor) { _, cursor in
                guard let cursor else { return }
                withAnimation(reduceMotion ? nil : .easeOut(duration: 0.15)) { proxy.scrollTo(cursor) }
            }
        }
    }

    private var emptyResults: some View {
        let searching = !list.query.isEmpty
        return VStack(spacing: 8) {
            Image(systemName: searching ? "magnifyingglass" : "tray")
                .font(.system(size: emptyIconSize)).foregroundStyle(Palette.textFaint)
                .accessibilityHidden(true)
            Text(searching ? "No matches" : "No accounts")
                .font(Typo.label(13)).foregroundStyle(Palette.textSecondary)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private var footer: some View {
        HStack {
            Button { onOpenApp() } label: {
                HStack(spacing: 8) {
                    Text("Open Tessera").foregroundStyle(Palette.textPrimary)
                    Text("⌘O").foregroundStyle(Palette.textFaint).accessibilityHidden(true)
                }
                .font(Typo.label(12))
            }
            .buttonStyle(.bordered)
            .controlSize(.small)
            .keyboardShortcut(Self.openShortcut)
            Spacer()
        }
        .padding(.horizontal, 12).padding(.vertical, 8)
    }

    static func copyTarget(_ id: String?, in accounts: [Account]) -> Account? {
        guard let id, let account = accounts.first(where: { $0.id == id }), RowCode(account).hasCode else { return nil }
        return account
    }

    private func copy(_ id: String?, from accounts: [Account]) {
        guard copied == nil, let account = Self.copyTarget(id, in: accounts) else { return }
        let now = clock.refresh()
        if account.type == .hotp {
            Task { @MainActor in
                if await model.copyConfirmed(account, at: now) { close(after: CopiedRow(id: account.id, next: false)) }
            }
        } else {
            let row = CopiedRow(id: account.id, next: CodeTiming.shouldCopyNext(account, at: now))
            if model.copyFromQuickAccess(account, at: now) { close(after: row) }
        }
    }

    private func close(after row: CopiedRow) {
        guard let hold = QuickAccessList.copiedFlagHold(reduceMotion: reduceMotion) else { return onClose() }
        copied = row
        Task { @MainActor in
            try? await Task.sleep(for: hold)
            onClose()
        }
    }

    // MARK: Locked

    private func lockedContent(touchID: Bool) -> some View {
        VStack(spacing: 14) {
            MosaicMark(side: 40)
                .accessibilityHidden(true)
            Text("Tessera is locked").font(Typo.display(17)).foregroundStyle(Palette.textPrimary)
            Button { model.unlock() } label: {
                Label(touchID ? "Unlock with Touch ID" : "Unlock", systemImage: touchID ? "touchid" : "lock.open")
                    .font(Typo.label(13, .semibold)).foregroundStyle(Palette.onAccent)
                    .frame(maxWidth: 220).padding(.vertical, 9)
                    .background(Palette.accentFill, in: RoundedRectangle(cornerRadius: 10))
            }
            .buttonStyle(.plain)
            .keyboardShortcut(.defaultAction)
            if let e = model.errorMessage { ErrorLine(e) }
        }
        .padding(28)
        .frame(maxWidth: .infinity)
    }

    private var needsWindowContent: some View {
        VStack(spacing: 14) {
            MosaicMark(side: 40)
                .accessibilityHidden(true)
            Text("Tessera is locked").font(Typo.display(17)).foregroundStyle(Palette.textPrimary)
            Text("Open Tessera to unlock your vault.")
                .font(Typo.label(12)).foregroundStyle(Palette.textSecondary)
            Button { onOpenApp() } label: {
                Text("Open Tessera")
                    .font(Typo.label(13, .semibold)).foregroundStyle(Palette.onAccent)
                    .frame(maxWidth: 220).padding(.vertical, 9)
                    .background(Palette.accentFill, in: RoundedRectangle(cornerRadius: 10))
            }
            .buttonStyle(.plain)
            .keyboardShortcut(.defaultAction)
        }
        .padding(28)
        .frame(maxWidth: .infinity)
    }
}
