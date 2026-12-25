import Foundation

/// Everything in a scope, in a fixed order, and the place reached in it.
/// Items already in the chute are skipped, unless someone goes to one on purpose.
struct Deck {
    typealias Test = (String) -> Bool

    let scope: Scope
    private(set) var ids: [String]
    /// Equal to the number of items once everything has been seen.
    private(set) var position: Int
    /// What was passed since the start or the last jump, most recent last.
    private var trail: [String] = []

    init(scope: Scope, ids: [String], from first: String? = nil, isQueued: Test) {
        self.scope = scope
        self.ids = ids
        position = first.flatMap { ids.firstIndex(of: $0) } ?? ids.firstIndex { !isQueued($0) } ?? ids.count
    }

    var current: String? { position < ids.count ? ids[position] : nil }
    /// The item passed last. After a jump it is simply the one before.
    var previous: String? { trail.last ?? (position > 0 ? ids[position - 1] : nil) }
    var hasMoved: Bool { !trail.isEmpty }

    /// The current item and the ones that follow it.
    func upcoming(_ count: Int, isQueued: Test) -> [String] {
        guard let current else { return [] }
        var found = [current]
        for id in ids[(position + 1)...] {
            if found.count >= count { break }
            if !isQueued(id) { found.append(id) }
        }
        return found
    }

    mutating func advance(isQueued: Test) {
        guard let current else { return }
        trail.append(current)
        position = ids[(position + 1)...].firstIndex { !isQueued($0) } ?? ids.count
    }

    @discardableResult
    mutating func goBack() -> String? {
        guard let previous, let index = ids.firstIndex(of: previous) else { return nil }
        _ = trail.popLast()
        position = index
        return previous
    }

    /// Returns false if the item isn't part of this deck.
    @discardableResult
    mutating func jump(to id: String) -> Bool {
        guard let index = ids.firstIndex(of: id) else { return false }
        if index != position {
            position = index
            trail = []
        }
        return true
    }

    /// Drops items that have left the library.
    mutating func keepOnly(_ exists: Test, isQueued: Test) {
        let isCurrentGone = current.map { !exists($0) } ?? false
        position = ids[..<position].filter(exists).count
        ids = ids.filter(exists)
        trail = trail.filter(exists)
        if isCurrentGone { position = ids[position...].firstIndex { !isQueued($0) } ?? ids.count }
    }
}
