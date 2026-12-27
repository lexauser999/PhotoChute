import Foundation

/// Everything in a scope, in a fixed order, and the place reached in it.
/// Items already in the chute are skipped, unless someone goes to one on purpose.
/// Whoever calls says what to skip, since kept items can be skipped as well.
struct Deck {
    typealias Test = (String) -> Bool

    /// What one decision did to one item.
    struct Change: Equatable {
        let id: String
        let wasQueued: Bool
        var wasReviewed = false
        /// What was decided. If something else changed it since, undo leaves that alone.
        var isQueued = false
    }

    /// The frames that had been chosen from a burst before a decision.
    struct Pick: Equatable {
        let burst: String
        let was: [String]?
    }

    /// One decision, with what is needed to take back all of it. It can cover several items.
    struct Action: Equatable {
        /// Where undo returns to. Nil stays where it is.
        var place: String?
        var changes: [Change]
        var picks: [Pick] = []

        init(place: String?, changes: [Change], picks: [Pick] = []) {
            self.place = place
            self.changes = changes
            self.picks = picks
        }

        init(id: String, wasQueued: Bool, wasReviewed: Bool = false, isQueued: Bool = false) {
            self.init(place: id, changes: [Change(id: id, wasQueued: wasQueued, wasReviewed: wasReviewed, isQueued: isQueued)])
        }

        /// Whether it put the item it returns to into the trash.
        var isTrashing: Bool { changes.contains { $0.id == place && $0.isQueued && !$0.wasQueued } }
    }

    let scope: Scope
    /// Only one kind of item of the scope, if someone chose that.
    let part: MediaFilter
    /// What swiping goes through.
    private(set) var ids: [String]
    /// The whole set. More than `ids` once someone goes on with only what is left.
    private(set) var all: [String]
    private(set) var isReversed: Bool
    /// Equal to the number of items once everything has been seen.
    private(set) var position: Int
    /// What was passed since the start or the last jump, most recent last.
    private var trail: [String] = []
    private(set) var actions: [Action] = []
    /// Someone picked the item to start with.
    private(set) var startsAtChoice: Bool
    /// Another one whenever the items change.
    private(set) var version = UUID()

    init(
        scope: Scope, part: MediaFilter = .all, ids: [String], isReversed: Bool = false, from first: String? = nil,
        isSkipped: Test
    ) {
        self.scope = scope
        self.part = part
        self.ids = isReversed ? ids.reversed() : ids
        self.all = self.ids
        self.isReversed = isReversed
        startsAtChoice = first != nil
        let all = self.ids
        position = first.flatMap { all.firstIndex(of: $0) } ?? all.firstIndex { !isSkipped($0) } ?? all.count
    }

    var current: String? { position < ids.count ? ids[position] : nil }
    /// Where this ended, also if that item is in the trash.
    var last: String? { trail.last ?? (position > 0 ? ids[position - 1] : nil) }
    var hasMoved: Bool { !trail.isEmpty || !actions.isEmpty }
    /// Going through what was left, without what had been decided before.
    var isOnlyOpen: Bool { ids.count < all.count }

    /// Goes on with what is still open, and leaves out everything else in both directions.
    /// What is decided from then on can still be swiped back to.
    mutating func continueOpen(isDone: Test) {
        let open = all.filter { !isDone($0) }
        guard !open.isEmpty else { return }
        ids = open
        version = UUID()
        trail = []
        position = 0
        startsAtChoice = false
    }

    /// The whole set again, at the same place.
    mutating func showAll() {
        guard isOnlyOpen else { return }
        let place = current
        ids = all
        version = UUID()
        position = place.flatMap { ids.firstIndex(of: $0) } ?? ids.count
    }

    /// Items that are open again have to be reachable again.
    private mutating func bringBack(_ action: Action) {
        guard isOnlyOpen else { return }
        let open = action.changes.filter { !$0.wasQueued && !$0.wasReviewed }.map(\.id) + [action.place].compactMap { $0 }
        let shown = Set(ids).union(open)
        guard shown.count > ids.count else { return }
        let place = current
        ids = all.filter(shown.contains)
        version = UUID()
        position = place.flatMap { ids.firstIndex(of: $0) } ?? ids.count
    }

    /// The item passed last. After a jump it is simply the one before. What is in the trash has left the deck,
    /// so nobody can swipe back to it.
    func previous(isQueued: Test) -> String? {
        trail.last { !isQueued($0) } ?? ids[..<position].last { !isQueued($0) }
    }

    /// The first item that is still open, if something further back is already done.
    /// Works in any order, and also after jumping around.
    func resumePoint(isDone: Test) -> Int? { resumePoint(firstOpen: firstOpen(isDone: isDone)) }

    func resumePoint(firstOpen index: Int?) -> Int? {
        guard let index, index > 0, index != position else { return nil }
        return index
    }

    /// `start` is for callers who know that everything before it is done.
    func firstOpen(from start: Int = 0, isDone: Test) -> Int? {
        start < ids.count ? ids[start...].firstIndex { !isDone($0) } : nil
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
        advance(Action(id: current, wasQueued: wasQueued, wasReviewed: wasReviewed, isQueued: isQueued), isSkipped: isSkipped)
    }

    mutating func advance(_ action: Action, isSkipped: Test) {
        guard let current else { return }
        actions.append(action)
        trail.append(current)
        position = ids[(position + 1)...].firstIndex { !isSkipped($0) } ?? ids.count
    }

    /// Something was decided without swiping, for instance in the large view. Undo has to know about it.
    mutating func note(_ action: Action) { actions.append(action) }

    /// Only looks back. No decision changes.
    @discardableResult
    mutating func goBack(isQueued: Test) -> String? {
        guard let previous = previous(isQueued: isQueued), let index = ids.firstIndex(of: previous) else { return nil }
        trail = trail.lastIndex(of: previous).map { Array(trail[..<$0]) } ?? []
        position = index
        return previous
    }

    /// Returns to the item decided last, wherever it is, and says how everything was before.
    mutating func undo() -> Action? {
        guard let action = actions.popLast() else { return nil }
        bringBack(action)
        if let place = action.place, let index = ids.firstIndex(of: place) {
            trail = trail.lastIndex(of: place).map { Array(trail[..<$0]) } ?? []
            position = index
        }
        return action
    }

    /// Removes the decision about exactly these items, because it was taken back somewhere else.
    mutating func take(_ items: [String]) -> Action? {
        let wanted = Set(items)
        guard let index = actions.lastIndex(where: { Set($0.changes.map(\.id)) == wanted }) else { return nil }
        let action = actions.remove(at: index)
        bringBack(action)
        return action
    }

    /// The other way round, from the first item that is still open. Everything can still be undone.
    mutating func reverse(isDone: Test, isSkipped: Test) {
        ids.reverse()
        all.reverse()
        isReversed.toggle()
        version = UUID()
        trail = []
        position = ids.firstIndex { !isDone($0) } ?? ids.firstIndex { !isSkipped($0) } ?? ids.count
    }

    /// Moves on if the current item is one to be skipped from now on.
    mutating func pass(isSkipped: Test) {
        startsAtChoice = false
        guard let current, isSkipped(current) else { return }
        position = ids[position...].firstIndex { !isSkipped($0) } ?? ids.count
    }

    /// Back to the first item. Everything can still be undone.
    mutating func restart(isSkipped: Test) {
        showAll()
        trail = []
        position = ids.firstIndex { !isSkipped($0) } ?? ids.count
    }

    /// Returns false if the item isn't part of this deck.
    @discardableResult
    mutating func jump(to id: String) -> Bool {
        // Someone who picks an item that was left out wants to see its neighbours too.
        if isOnlyOpen, !ids.contains(id), all.contains(id) { showAll() }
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
        all = all.filter(exists)
        version = UUID()
        trail = trail.filter(exists)
        actions = actions.compactMap { action in
            var left = action
            left.changes = action.changes.filter { exists($0.id) }
            if let place = action.place, !exists(place) { left.place = nil }
            return left.changes.isEmpty && left.place == nil ? nil : left
        }
        if isCurrentGone { position = ids[position...].firstIndex { !isSkipped($0) } ?? ids.count }
    }
}
