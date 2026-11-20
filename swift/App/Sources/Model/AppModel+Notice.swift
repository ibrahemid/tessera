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

extension AppModel {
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

    func showPendingNotice() {
        guard let next = pendingNotice else { return }
        pendingNotice = nil
        guard !isLocked else { return }
        notice = next
    }
}
