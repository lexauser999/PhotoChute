import Foundation

/// The order in which items are reviewed. Everything before `position` has been passed,
/// so going back is a step, not a search.
struct Deck {
    let scope: Scope
    private(set) var ids: [String]
    private(set) var position: Int
    /// Where this session began. Earlier entries only exist so that they can be undone.
    private(set) var start: Int

    init(scope: Scope, passed: [String] = [], upcoming: [String]) {
        self.scope = scope
        ids = passed + upcoming
        position = passed.count
        start = passed.count
    }

    var current: String? { position < ids.count ? ids[position] : nil }
    var previous: String? { position > 0 ? ids[position - 1] : nil }
    var left: Int { ids.count - position }
    var reviewed: ArraySlice<String> { ids[min(start, position)..<position] }
    var total: Int { ids.count - start }

    func upcoming(_ count: Int) -> ArraySlice<String> { ids[position...].prefix(count) }

    mutating func advance() {
        if position < ids.count { position += 1 }
    }

    @discardableResult
    mutating func goBack() -> String? {
        guard position > 0 else { return nil }
        position -= 1
        start = min(start, position)
        return ids[position]
    }

    /// Decided somewhere else: counts as passed, and can be undone here.
    mutating func markPassed(_ id: String) {
        guard let index = ids[position...].firstIndex(of: id) else { return }
        ids.remove(at: index)
        ids.insert(id, at: position)
        position += 1
    }

    /// Undecided somewhere else: comes up next, if it was part of this deck.
    mutating func bringBack(_ id: String) {
        guard let index = ids[..<position].lastIndex(of: id) else { return }
        ids.remove(at: index)
        position -= 1
        if index < start { start -= 1 }
        ids.insert(id, at: position)
    }

    /// Drops items that have left the library.
    mutating func keepOnly(_ exists: (String) -> Bool) {
        let passed = ids[..<position]
        let newStart = ids[..<start].filter(exists).count
        let newPosition = passed.filter(exists).count
        ids = ids.filter(exists)
        position = newPosition
        start = newStart
    }
}
