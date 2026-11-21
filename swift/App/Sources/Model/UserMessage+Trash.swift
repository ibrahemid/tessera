import Foundation

enum TrashError: Error, Equatable, LocalizedError {
    case purgeChanged(Int)
    case undoStale([String])
    case undoFolderStale(String)
    case undoTagStale(String)
    case undoOrderStale

    var errorDescription: String? { UserMessage.text(for: self) }
}

extension UserMessage {
    static let undoButton = "Undo"
    static let moveToTrash = "Move to Trash"
    static let moveToTrashUndoName = moveToTrash
    static let removeFolderUndoName = "Remove Folder"
    static let renameTagUndoName = "Rename Tag"
    static let removeTagUndoName = "Remove Tag"
    static let sortAutomaticallyUndoName = "Sort Automatically"
    static let emptiedTrash = "Emptied the Trash"
    static let clearedManualOrder = "Sorted by name"
    static let restoredManualOrder = "Restored your order"

    static func accountSubject(_ names: [String]) -> String {
        names.count == 1 ? names[0] : "\(names.count) accounts"
    }

    static func movedToTrash(_ subject: String) -> String { "Moved \(subject) to the Trash" }

    static func movedDuplicatesToTrash(_ count: Int) -> String {
        count == 1 ? "Moved 1 duplicate to the Trash" : "Moved \(count) duplicates to the Trash"
    }

    static func restored(_ subject: String) -> String { "Restored \(subject)" }

    static func deletedPermanently(_ subject: String) -> String { "Deleted \(subject) permanently" }

    static func removedFolder(_ name: String) -> String { "Removed the \(name) folder" }

    static func restoredFolder(_ name: String) -> String { "Restored the \(name) folder" }

    static func renamedTag(_ old: String, to new: String) -> String { "Renamed #\(old) to #\(new)" }

    static func mergedTag(_ old: String, into new: String) -> String { "Merged #\(old) into #\(new)" }

    static func removedTag(_ name: String) -> String { "Removed #\(name) from every account" }

    static func restoredTag(_ name: String) -> String { "Restored #\(name)" }

    static func text(for e: TrashError) -> String {
        switch e {
        case .purgeChanged(let count):
            return count == 1
                ? "Nothing was deleted: 1 account changed after you confirmed."
                : "Nothing was deleted: \(count) accounts changed after you confirmed."
        case .undoStale(let names):
            return names.count == 1
                ? "Couldn’t restore \(names[0]): it changed after it moved to the Trash."
                : "Couldn’t restore \(names.count) accounts: they changed after they moved to the Trash."
        case .undoFolderStale(let name):
            return "Couldn’t restore the \(name) folder: its accounts changed after the removal."
        case .undoTagStale(let name):
            return "Couldn’t restore #\(name): its accounts changed since."
        case .undoOrderStale:
            return "Couldn’t restore your order: the list changed after sorting."
        }
    }

    struct PurgeConfirmation: Equatable {
        let title: String
        let message: String
        let action: String
    }

    static func deletePermanentlyConfirmation(_ names: [String]) -> PurgeConfirmation {
        PurgeConfirmation(title: "Delete \(accountSubject(names)) permanently?",
                          message: "You can’t undo this.",
                          action: "Delete Permanently")
    }

    static func emptyTrashConfirmation(_ names: [String]) -> PurgeConfirmation {
        PurgeConfirmation(title: "Empty the Trash?",
                          message: "Deletes \(accountSubject(names)) permanently. You can’t undo this.",
                          action: "Empty Trash")
    }
}
