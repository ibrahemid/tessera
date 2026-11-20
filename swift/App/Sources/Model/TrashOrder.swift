import Foundation
import TesseraCore

enum TrashOrder {
    /// The trashed accounts, most recently trashed first and in the core
    /// display order within the same second, as `tess trash` lists them.
    static func newestFirst(_ accounts: [Account]) -> [Account] {
        Account.sortedForDisplay(Account.trashed(accounts)).enumerated().sorted { lhs, rhs in
            lhs.element.deletedAt != rhs.element.deletedAt
                ? lhs.element.deletedAt > rhs.element.deletedAt
                : lhs.offset < rhs.offset
        }.map(\.element)
    }
}

enum TrashDate {
    /// The row label for an account trashed at `deletedAt`: relative for the
    /// last week, a date before that.
    static func label(deletedAt: Int64, now: Date, locale: Locale = .current, timeZone: TimeZone = .current) -> String {
        let deleted = Date(timeIntervalSince1970: TimeInterval(deletedAt))
        let elapsed = now.timeIntervalSince(deleted)
        if elapsed < 60 { return "Deleted just now" }
        if elapsed < 7 * 86_400 {
            let relative = RelativeDateTimeFormatter()
            relative.dateTimeStyle = .named
            relative.unitsStyle = .full
            relative.locale = locale
            return "Deleted \(relative.localizedString(for: deleted, relativeTo: now))"
        }
        let style = Date.FormatStyle(date: .abbreviated, time: .omitted, locale: locale, timeZone: timeZone)
        return "Deleted \(deleted.formatted(style))"
    }
}
