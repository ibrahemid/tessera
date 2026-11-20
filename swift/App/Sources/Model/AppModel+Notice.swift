import Foundation

struct NoticeAction: Equatable {
    let id: UUID
    let title: String
    let perform: @MainActor () -> Void

    static func == (lhs: NoticeAction, rhs: NoticeAction) -> Bool { lhs.id == rhs.id }
}

extension NoticeAction {
    init(title: String, perform: @escaping @MainActor () -> Void) {
        self.init(id: UUID(), title: title, perform: perform)
    }
}

enum NoticeSource { case action, background }

/// A report kept for the vault it is about.
struct HeldKeyChangeReport: Equatable {
    let text: String
    let vaultPath: String
}

extension AppModel.Notice {
    /// How long the capsule stays up while the pointer is outside it.
    var lifetime: Duration {
        switch self {
        case .info: return .seconds(2.6)
        case .failure: return .seconds(6)
        case .undoable: return .seconds(8)
        }
    }

    var isFailure: Bool {
        if case .failure = self { return true }
        return false
    }
}

/// One undo offered twice, by the notice and by the window's undo manager;
/// whichever runs first spends it.
@MainActor
final class UndoTicket {
    private(set) var isSpent = false

    func spend() -> Bool {
        guard !isSpent else { return false }
        isSpent = true
        return true
    }
}

extension AppModel {
    /// Shows `text` with an Undo button and registers the same `undo` on
    /// `undoManager` under `actionName`. Either path runs `undo` once.
    @discardableResult
    func offerUndo(_ text: String, actionName: String, undoManager: UndoManager?,
                   undo: @escaping @MainActor () -> Void) -> UndoTicket {
        let ticket = UndoTicket()
        let action = NoticeAction(title: UserMessage.undoButton) { [weak undoManager] in
            guard ticket.spend() else { return }
            undoManager?.removeAllActions(withTarget: ticket)
            undo()
        }
        undoManager?.registerUndo(withTarget: ticket) { [ticket] _ in
            guard ticket.spend() else { return }
            undo()
        }
        undoManager?.setActionName(actionName)
        present(.undoable(text, action))
        return ticket
    }

    func present(_ notice: Notice, source: NoticeSource = .action) {
        if source == .background, case .undoable = self.notice {
            pendingNotice = notice
            return
        }
        self.notice = notice
    }

    func clearNotice() {
        pendingNotice = nil
        notice = nil
    }

    /// Closes `shown` if it is still the current notice; a waiting background
    /// notice then takes its place.
    func dismissNotice(_ shown: Notice) {
        guard notice == shown else { return }
        notice = nil
    }

    func showPendingNotice() {
        guard let next = pendingNotice else { return }
        pendingNotice = nil
        guard !isLocked else { return }
        notice = next
    }

    /// Shows `text` once the main window is key with this vault open: an
    /// unlock in the quick access panel has no capsule to show it in.
    func presentKeyChangeReport(_ text: String) {
        heldKeyChangeReport = HeldKeyChangeReport(text: text, vaultPath: store.vaultURL.path)
        showHeldKeyChangeReport()
    }

    func mainWindowKeyChanged(_ isKey: Bool) {
        isMainWindowKey = isKey
        showHeldKeyChangeReport()
    }

    func showHeldKeyChangeReport() {
        guard isMainWindowKey, !isLocked, let held = heldKeyChangeReport else { return }
        heldKeyChangeReport = nil
        guard held.vaultPath == store.vaultURL.path else { return }
        present(.info(held.text))
    }
}
