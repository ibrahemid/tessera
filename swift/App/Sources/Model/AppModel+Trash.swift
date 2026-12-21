import Foundation
import TesseraCore

extension AppModel {
    /// Moves the live accounts among `ids` to the Trash and offers Undo, which
    /// restores only the accounts still carrying this delete's stamp.
    func trash(_ ids: Set<String>, undoManager: UndoManager? = nil) {
        let targets = vaultAccounts.filter { ids.contains($0.id) && !$0.isTrashed }
        guard !targets.isEmpty else { return }
        let moving = Set(targets.map(\.id)), stamp = Int64(Date().timeIntervalSince1970)
        guard admitsAccountChange(), mutate({ VaultEdit.trash(moving, at: stamp, in: &$0) }) else { return }
        let names = targets.map(\.displayName)
        offerTrashUndo(UserMessage.movedToTrash(UserMessage.accountSubject(names)), names: names,
                       stamps: moving.stamped(stamp), undoManager: undoManager)
    }

    /// Brings the trashed accounts among `ids` back to the list.
    func restore(_ ids: Set<String>) {
        let targets = vaultAccounts.filter { ids.contains($0.id) && $0.isTrashed }
        guard !targets.isEmpty else { return }
        let restoring = Set(targets.map(\.id)), stamp = Int64(Date().timeIntervalSince1970)
        guard admitsAccountChange(), mutate({ VaultEdit.restore(restoring, at: stamp, in: &$0) }) else { return }
        present(.info(UserMessage.restored(UserMessage.accountSubject(targets.map(\.displayName)))))
    }

    /// Deletes the trashed accounts in `snapshot` for good, or none of them
    /// when any changed since the snapshot was taken.
    func deletePermanently(_ snapshot: [Account]) {
        let wanted = snapshot.filter(\.isTrashed)
        purge(wanted, done: UserMessage.deletedPermanently(UserMessage.accountSubject(wanted.map(\.displayName))))
    }

    /// Deletes every account of the `snapshot` Trash for good, or none of them
    /// when any changed since the snapshot was taken.
    func emptyTrash(_ snapshot: [Account]) {
        purge(snapshot.filter(\.isTrashed), done: UserMessage.emptiedTrash)
    }

    func offerTrashUndo(_ text: String, names: [String], stamps: [String: Int64], undoManager: UndoManager?) {
        offerUndo(text, actionName: UserMessage.moveToTrashUndoName, undoManager: undoManager) { [weak self] in
            self?.undoTrash(stamps, names: names)
        }
    }

    private func undoTrash(_ stamps: [String: Int64], names: [String]) {
        let back = vaultAccounts.filter { $0.isTrashed && stamps[$0.id] == $0.deletedAt }.map(\.displayName)
        let stamp = Int64(Date().timeIntervalSince1970)
        stageReporting({ accounts in
            if VaultEdit.restoreIfStamped(stamps, at: stamp, in: &accounts) == 0 { throw TrashError.undoStale(names) }
        }, done: UserMessage.restored(UserMessage.accountSubject(back)))
    }

    private func purge(_ wanted: [Account], done text: String) {
        guard !wanted.isEmpty else { return }
        stageReporting({ accounts in
            let result = VaultEdit.purge(unchangedSince: wanted, in: &accounts)
            if result.changed > 0 { throw TrashError.purgeChanged(result.changed) }
        }, done: text)
    }

    /// Stages `change` and shows `text`, or the failure `change` raises on the
    /// shown list now or on the fresh file at commit, which then reloads.
    func stageReporting(_ change: @escaping AccountChange, done text: String) {
        let commit: Task<CommitOutcome, Never>
        do {
            try checkAccountChange()
            commit = try stage(change, onFailure: .reload)
        } catch {
            presentTrashFailure(error)
            return
        }
        present(.info(text))
        let generation = lockGeneration
        Task { @MainActor [weak self] in
            guard case .failed(let error) = await commit.value, let self, generation == self.lockGeneration else { return }
            self.presentTrashFailure(error)
        }
    }

    private func presentTrashFailure(_ error: any Error) {
        if let trashError = error as? TrashError {
            present(.failure(UserMessage.text(for: trashError)))
        } else {
            reportFailure(error)
        }
    }
}

extension Set<String> {
    func stamped(_ stamp: Int64) -> [String: Int64] {
        Dictionary(uniqueKeysWithValues: map { ($0, stamp) })
    }
}
