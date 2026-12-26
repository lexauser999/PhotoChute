import Foundation

/// Everything in a scope, in a fixed order, and the place reached in it.
/// Items already in the chute are skipped, unless someone goes to one on purpose.
/// Whoever calls says what to skip, since kept items can be skipped as well.
struct Deck {
    typealias Test = (String) -> Bool

    /// One decision, with what is needed to take it back.
    struct Action: Equatable {
        let id: String
        let wasQueued: Bool
        var wasReviewed = false
        /// What was decided. If something else changed it since, undo leaves that alone.
        var isQueued = false
    }

    let scope: Scope
    private(set) var ids: [String]
    private(set) var isReversed: Bool
    /// Equal to the number of items once everything has been seen.
    private(set) var position: Int
    /// What was passed since the start or the last jump, most recent last.
    private var trail: [String] = []
    private(set) var actions: [Action] = []
    /// Someone picked the item to start with.
    let startsAtChoice: Bool

    init(scope: Scope, ids: [String], isReversed: Bool = false, from first: String? = nil, isSkipped: Test) {
        self.scope = scope
        self.ids = isReversed ? ids.reversed() : ids
        self.isReversed = isReversed
        startsAtChoice = first != nil
        let all = self.ids
        position = first.flatMap { all.firstIndex(of: $0) } ?? all.firstIndex { !isSkipped($0) } ?? all.count
    }

    var current: String? { position < ids.count ? ids[position] : nil }
    /// The item passed last. After a jump it is simply the one before.
    var previous: String? { trail.last ?? (position > 0 ? ids[position - 1] : nil) }
    var hasMoved: Bool { !trail.isEmpty || !actions.isEmpty }

    /// The first item that is still open, if something further back is already done.
    /// Works in any order, and also after jumping around.
    func resumePoint(isDone: Test) -> Int? {
        guard let index = ids.firstIndex(where: { !isDone($0) }), index > 0, index != position else { return nil }
        return index
    }

    /// The current item and the ones that follow it.
    func upcoming(_ count: Int, isSkipped: Test) -> [String] {
        guard let current else { return [] }
        var found = [current]
        for id in ids[(position + 1)...] {
            if found.count >= count { break }
            if !isSkipped(id) { found.append(id) }
        }
        return found
    }

    /// Call after the decision has been made, so that `isSkipped` already includes it.
    mutating func advance(
        wasQueued: Bool, wasReviewed: Bool = false, isQueued: Bool = false, isSkipped: Test
    ) {
        guard let current else { return }
        actions.append(Action(id: current, wasQueued: wasQueued, wasReviewed: wasReviewed, isQueued: isQueued))
        trail.append(current)
        position = ids[(position + 1)...].firstIndex { !isSkipped($0) } ?? ids.count
    }

    /// Only looks back. No decision changes.
    @discardableResult
    mutating func goBack() -> String? {
        guard let previous, let index = ids.firstIndex(of: previous) else { return nil }
        _ = trail.popLast()
        position = index
        return previous
    }

    /// Returns to the item decided last, wherever it is, and says how it was before.
    mutating func undo() -> Action? {
        guard let action = actions.popLast(), let index = ids.firstIndex(of: action.id) else { return nil }
        trail = trail.lastIndex(of: action.id).map { Array(trail[..<$0]) } ?? []
        position = index
        return action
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
    mutating func keepOnly(_ exists: Test, isSkipped: Test) {
        let isCurrentGone = current.map { !exists($0) } ?? false
        position = ids[..<position].filter(exists).count
        ids = ids.filter(exists)
        trail = trail.filter(exists)
        actions = actions.filter { exists($0.id) }
        if isCurrentGone { position = ids[position...].firstIndex { !isSkipped($0) } ?? ids.count }
    }
}
