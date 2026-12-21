import Foundation
import TesseraCore

enum ListSort: String, CaseIterable {
    case standard
    case dateAdded

    var allowsReorder: Bool { self == .standard }

    func title(hasManualOrder: Bool) -> String {
        switch self {
        case .standard: hasManualOrder ? "My Order" : "Name"
        case .dateAdded: "Date Added"
        }
    }

    /// `accounts`, given in the standard display order, in this sort.
    func ordered(_ accounts: [Account]) -> [Account] {
        guard self == .dateAdded else { return accounts }
        return accounts.enumerated().sorted { lhs, rhs in
            let l = lhs.element.createdAt, r = rhs.element.createdAt
            if (l > 0) != (r > 0) { return l > 0 }
            return l != r ? l > r : lhs.offset < rhs.offset
        }.map(\.element)
    }
}

extension AppModel {
    static let listSortPrefKey = "tessera.listSort"

    var listSort: ListSort {
        get { dependencies.defaults.string(forKey: Self.listSortPrefKey).flatMap(ListSort.init(rawValue:)) ?? .standard }
        set { dependencies.defaults.set(newValue.rawValue, forKey: Self.listSortPrefKey) }
    }
}
