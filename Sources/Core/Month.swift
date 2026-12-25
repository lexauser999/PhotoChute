import Foundation

/// A calendar month, used to split the library into parts that can be finished.
struct Month: Hashable, Comparable {
    let year: Int
    let month: Int

    /// Photos without a creation date. Sorts as the oldest.
    static let undated = Month(year: 0, month: 0)

    init(year: Int, month: Int) {
        self.year = year
        self.month = month
    }

    init(_ date: Date?, calendar: Calendar) {
        guard let date else { self = .undated; return }
        let parts = calendar.dateComponents([.year, .month], from: date)
        self.init(year: parts.year ?? 0, month: parts.month ?? 0)
    }

    /// Reads the form written by `key`.
    init?(key: String) {
        let parts = key.split(separator: "-").compactMap { Int($0) }
        guard parts.count == 2 else { return nil }
        self.init(year: parts[0], month: parts[1])
    }

    var key: String { "\(year)-\(month)" }

    static func < (a: Month, b: Month) -> Bool { (a.year, a.month) < (b.year, b.month) }
}
