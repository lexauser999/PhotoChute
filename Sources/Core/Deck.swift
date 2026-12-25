import Foundation

/// Everything in a scope, in a fixed order, and the place reached in it.
/// Items already in the chute are skipped, unless someone goes to one on purpose.
struct Deck {
    typealias Test = (String) -> Bool

    /// One decision, with what is needed to take it back.
    struct Action: Equatable {
        let id: String
        let wasQueued: Bool
        /// How far the month had been reviewed before.
        var place: Date?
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

    init(scope: Scope, ids: [String], isReversed: Bool = false, from first: String? = nil, isQueued: Test) {
        self.scope = scope
        self.ids = isReversed ? ids.reversed() : ids
        self.isReversed = isReversed
        startsAtChoice = first != nil
        let all = self.ids
        position = first.flatMap { all.firstIndex(of: $0) } ?? all.firstIndex { !isQueued($0) } ?? all.count
    }

    var current: String? { position < ids.count ? ids[position] : nil }
    /// The item passed last. After a jump it is simply the one before.
    var previous: String? { trail.last ?? (position > 0 ? ids[position - 1] : nil) }
    var hasMoved: Bool { !trail.isEmpty || !actions.isEmpty }

    /// Whether everything before the current item is done, so that a place can be kept here.
    /// After a jump over undecided items it isn't.
    func followsOn(isDone: Test) -> Bool { ids[..<position].allSatisfy(isDone) }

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

    /// Call after the decision has been made, so that `isQueued` already includes it.
    mutating func advance(wasQueued: Bool, place: Date? = nil, isQueued: Test) {
        guard let current else { return }
        actions.append(Action(id: current, wasQueued: wasQueued, place: place))
        trail.append(current)
        position = ids[(position + 1)...].firstIndex { !isQueued($0) } ?? ids.count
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
    mutating func keepOnly(_ exists: Test, isQueued: Test) {
        let isCurrentGone = current.map { !exists($0) } ?? false
        position = ids[..<position].filter(exists).count
        ids = ids.filter(exists)
        trail = trail.filter(exists)
        actions = actions.filter { exists($0.id) }
        if isCurrentGone { position = ids[position...].firstIndex { !isQueued($0) } ?? ids.count }
    }
}
