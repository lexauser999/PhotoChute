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

    var key: String { "\(year)-\(month)" }

    static func < (a: Month, b: Month) -> Bool { (a.year, a.month) < (b.year, b.month) }
}
