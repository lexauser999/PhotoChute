import Foundation

/// What is remembered between launches: the chute, what was kept, and totals of what was deleted.
/// Nothing here touches the photo library.
struct ReviewState: Codable, Equatable {
    /// A smaller copy that was saved while its original still exists.
    struct Smaller: Codable, Equatable {
        let before: Int64
        let after: Int64
        /// The smaller item. Versions before 1.7 didn't write it down.
        var copy: String?
        /// The copy was deleted while its original was in the trash. The original is the last version then.
        var isCopyGone: Bool?
    }

    /// What a smaller copy was made from. Kept for as long as the copy exists.
    struct Made: Codable, Equatable {
        /// The size of what came first, also if it was made smaller more than once.
        let before: Int64
        let after: Int64
    }

    /// Counts something without making two states differ.
    struct Counter: Equatable {
        private(set) var value = 0
        mutating func raise() { value += 1 }
        static func == (a: Counter, b: Counter) -> Bool { true }
    }

    /// PhotoKit local identifiers, oldest first.
    private(set) var chute: [String] = []
    /// Items someone looked at and kept. Saved in a file of its own, because it can get long.
    private(set) var reviewed: Set<String> = []
    /// How far each month had been reviewed, from versions before 1.6. Turned into `reviewed` once.
    private(set) var places: [String: Date] = [:]
    /// How many items have been deleted through the chute so far, and roughly how large they were.
    /// Originals that have a smaller copy count below instead, so the two can be added up.
    private(set) var deletedCount = 0
    private(set) var deletedBytes: Int64 = 0
    /// Originals with a smaller copy, by identifier.
    private(set) var smaller: [String: Smaller] = [:]
    /// Smaller copies, by their own identifier, to tell later which videos were made smaller already.
    private(set) var made: [String: Made] = [:]
    /// The same, added up, once the originals are gone.
    private(set) var shrunkCount = 0
    private(set) var shrunkBefore: Int64 = 0
    private(set) var shrunkAfter: Int64 = 0
    /// Groups someone said don't belong together.
    private(set) var notSimilar: [[String]] = []
    /// Frames chosen from a burst, by burst. They survive when the rest of it is deleted.
    private(set) var pickedFrames: [String: [String]] = [:]
    /// Same content as `chute`, for fast lookup. Not saved.
    private var queued: Set<String> = []
    /// Raised whenever something may be undecided again. Not saved.
    private(set) var reopened = Counter()
    /// Which groups an item was set apart in. Not saved.
    private var apart: [String: [Int]] = [:]

    private enum CodingKeys: String, CodingKey {
        case chute, places, deletedCount, deletedBytes, smaller, shrunkCount, shrunkBefore, shrunkAfter
        case notSimilar, pickedFrames, made
    }

    func isQueued(_ id: String) -> Bool { queued.contains(id) }
    /// Decided one way or the other.
    func isDone(_ id: String) -> Bool { reviewed.contains(id) || queued.contains(id) }

    mutating func setQueued(_ isQueued: Bool, _ id: String) {
        guard isQueued != self.isQueued(id) else { return }
        if isQueued {
            chute.append(id)
            queued.insert(id)
        } else {
            chute.removeAll { $0 == id }
            queued.remove(id)
            if smaller[id]?.isCopyGone == true { smaller[id] = nil }
            reopened.raise()
        }
    }

    /// Many at once. One by one, taking thousands out would take a while.
    mutating func setQueued(_ isQueued: Bool, _ ids: [String]) {
        guard !isQueued, ids.count > 1 else { return ids.forEach { setQueued(isQueued, $0) } }
        let gone = Set(ids)
        chute.removeAll { gone.contains($0) }
        queued.subtract(gone)
        for id in ids where smaller[id]?.isCopyGone == true { smaller[id] = nil }
        reopened.raise()
    }

    mutating func setReviewed(_ isReviewed: Bool, _ ids: some Sequence<String>) {
        if isReviewed { return reviewed.formUnion(ids) }
        reviewed.subtract(ids)
        reopened.raise()
    }

    /// Takes back one decision, with everything it did. What was changed again since then stays.
    mutating func restore(_ action: Deck.Action) {
        let same = action.changes.filter { isQueued($0.id) == $0.isQueued && $0.wasQueued != $0.isQueued }
        setQueued(true, same.filter(\.wasQueued).map(\.id))
        setQueued(false, same.filter { !$0.wasQueued }.map(\.id))
        setReviewed(true, action.changes.filter(\.wasReviewed).map(\.id))
        setReviewed(false, action.changes.filter { !$0.wasReviewed }.map(\.id))
        for pick in action.picks { setPicked(pick.was, in: pick.burst) }
    }

    /// Turns the date an older version kept for a month into the items it stood for.
    /// Does nothing for months that aren't in the library right now.
    mutating func adopt(_ month: Month, _ items: [(id: String, date: Date?)]) {
        guard let place = places[month.key], !items.isEmpty else { return }
        reviewed.formUnion(items.filter { ($0.date ?? .distantFuture) <= place }.map(\.id))
        places[month.key] = nil
    }

    // MARK: Smaller copies

    mutating func addSmaller(_ id: String, before: Int64, after: Int64, copy: String? = nil) {
        smaller[id] = Smaller(before: before, after: after, copy: copy)
        if let copy { made[copy] = Made(before: made[id]?.before ?? before, after: after) }
    }

    /// The smaller copy that stands for this original, unless it is gone or about to go.
    func copy(of id: String) -> String? {
        guard hasSmallerCopy(id) else { return nil }
        return smaller[id]?.copy
    }

    /// The original that this copy was made from, for as long as the app knows of it.
    func original(of copy: String) -> String? {
        guard made[copy] != nil else { return nil }
        return smaller.first { $0.value.copy == copy && $0.value.isCopyGone != true }?.key
    }

    /// For what an older version left out.
    mutating func setCopy(_ copy: String, of id: String) {
        guard let pair = smaller[id] else { return }
        smaller[id]?.copy = copy
        made[copy] = Made(before: pair.before, after: pair.after)
    }

    /// Originals whose smaller copy is gone, or about to go. Deleting them would lose the last version.
    func lastVersions(among ids: [String], exists: (String) -> Bool) -> [String] {
        ids.filter { id in
            guard let pair = smaller[id] else { return false }
            guard pair.isCopyGone != true, let copy = pair.copy else { return true }
            return !exists(copy) || isQueued(copy)
        }
    }

    /// Not if that copy is in the trash. Then the original is the one that counts.
    func hasSmallerCopy(_ id: String) -> Bool {
        guard let pair = smaller[id], pair.isCopyGone != true else { return false }
        return pair.copy.map { !isQueued($0) } ?? true
    }

    var savedBytes: Int64 { max(0, shrunkBefore - shrunkAfter) }

    /// What emptying the chute would add to that.
    var waiting: (count: Int, bytes: Int64) {
        let found = smaller.filter { queued.contains($0.key) && hasSmallerCopy($0.key) }.values
        return (found.count, found.reduce(0) { $0 + max(0, $1.before - $1.after) })
    }

    // MARK: Similar photos and bursts

    mutating func setNotSimilar(_ ids: [String]) {
        guard !isNotSimilar(ids) else { return }
        for id in ids { apart[id, default: []].append(notSimilar.count) }
        notSimilar.append(ids)
    }

    /// Also true for what is left of such a group.
    func isNotSimilar(_ ids: [String]) -> Bool {
        guard let first = ids.first else { return true }
        return apart[first]?.contains { index in ids.allSatisfy(notSimilar[index].contains) } ?? false
    }

    mutating func takeBackNotSimilar(_ ids: [String]) {
        notSimilar.removeAll { $0 == ids }
        indexGroups()
    }

    private mutating func indexGroups() {
        apart = [:]
        for (index, group) in notSimilar.enumerated() { for id in group { apart[id, default: []].append(index) } }
    }

    mutating func setPicked(_ ids: [String]?, in burst: String) { pickedFrames[burst] = ids }

    // MARK: Deleting

    /// Drops items that have just been deleted from the library. `sizes` may lack some.
    mutating func markDeleted(_ ids: [String], sizes: [String: Int64] = [:]) {
        forgetCopies(Set(ids))
        for id in ids {
            if let pair = smaller.removeValue(forKey: id), pair.isCopyGone != true {
                shrunkCount += 1
                shrunkBefore += pair.before
                shrunkAfter += pair.after
            } else {
                deletedCount += 1
                deletedBytes += sizes[id] ?? 0
            }
        }
        forget(ids)
    }

    /// Items that were deleted somewhere else. If one is recovered later, it starts afresh.
    mutating func forget(_ ids: [String]) {
        let gone = Set(ids)
        forgetCopies(gone)
        for id in ids {
            guard let pair = smaller.removeValue(forKey: id), pair.isCopyGone != true else { continue }
            shrunkCount += 1
            shrunkBefore += pair.before
            shrunkAfter += pair.after
        }
        queued.subtract(gone)
        reviewed.subtract(gone)
        chute.removeAll { gone.contains($0) }
    }

    /// Nothing was saved if the smaller copy was deleted.
    private mutating func forgetCopies(_ gone: Set<String>) {
        if !made.isEmpty { for id in gone { made[id] = nil } }
        for (id, pair) in smaller where pair.copy.map(gone.contains) == true {
            if isQueued(id) { smaller[id]?.isCopyGone = true } else { smaller[id] = nil }
        }
    }

    /// Everything that is written down, to find out what of it is still in the library.
    var known: Set<String> {
        reviewed.union(chute).union(smaller.keys).union(made.keys)
            .union(smaller.values.compactMap { $0.isCopyGone == true ? nil : $0.copy })
    }

    /// Forgets items that were deleted while the app was closed. Returns whether anything changed.
    /// If most of them seem to be missing, the library is more likely not complete yet, as after moving to
    /// a new iPhone. Then nothing is forgotten.
    mutating func tidy(exists: (String) -> Bool) -> Bool {
        let known = self.known
        let picked = Set(pickedFrames.values.joined())
        let gone = known.filter { !picked.contains($0) && !exists($0) }
        guard gone.count <= max(20, known.count / 2) else { return false }
        let old = self
        if !gone.isEmpty { forget(Array(gone)) }
        notSimilar.removeAll { $0.filter(exists).count < 2 }
        indexGroups()
        return self != old
    }

    // MARK: Moving to another place

    /// The same with other identifiers. Items without a new one are left out.
    func renamed(_ name: (String) -> String?) -> ReviewState {
        var new = ReviewState()
        new.chute = chute.compactMap(name)
        new.queued = Set(new.chute)
        new.reviewed = Set(reviewed.compactMap(name))
        new.places = places
        (new.deletedCount, new.deletedBytes) = (deletedCount, deletedBytes)
        (new.shrunkCount, new.shrunkBefore, new.shrunkAfter) = (shrunkCount, shrunkBefore, shrunkAfter)
        for (id, pair) in smaller {
            guard let id = name(id) else { continue }
            var pair = pair
            if let copy = pair.copy {
                pair.copy = name(copy)
                // Not found, so it can't be relied on.
                if pair.copy == nil { pair.isCopyGone = true }
            }
            new.smaller[id] = pair
        }
        for (id, entry) in made { if let id = name(id) { new.made[id] = entry } }
        new.notSimilar = notSimilar.map { $0.compactMap(name) }.filter { $0.count > 1 }
        for (burst, frames) in pickedFrames {
            let found = frames.compactMap(name)
            if found.count == frames.count { new.pickedFrames[burst] = found }
        }
        new.indexGroups()
        return new
    }

    /// Adds what a backup knows. Whatever was decided here since then stays.
    mutating func merge(_ other: ReviewState) {
        let new = other.chute.filter { !isDone($0) }
        reviewed.formUnion(other.reviewed.filter { !isQueued($0) })
        setQueued(true, new)
        // Totals only grow, so the larger ones are the newer ones. Adding them up would count twice.
        if other.deletedCount + other.shrunkCount > deletedCount + shrunkCount {
            (deletedCount, deletedBytes) = (other.deletedCount, other.deletedBytes)
            (shrunkCount, shrunkBefore, shrunkAfter) = (other.shrunkCount, other.shrunkBefore, other.shrunkAfter)
        }
        smaller.merge(other.smaller) { mine, _ in mine }
        made.merge(other.made) { mine, _ in mine }
        pickedFrames.merge(other.pickedFrames) { mine, _ in mine }
        places.merge(other.places) { mine, _ in mine }
        for group in other.notSimilar { setNotSimilar(group) }
        reopened.raise()
    }

    // MARK: Kept items as a file

    var reviewedData: Data { Data(reviewed.sorted().joined(separator: "\n").utf8) }

    mutating func readReviewed(_ data: Data) {
        reviewed = Set(String(decoding: data, as: UTF8.self).split(separator: "\n").map(String.init))
    }
}

extension ReviewState {
    /// Every field may be missing, so files saved by older versions still load.
    init(from decoder: Decoder) throws {
        let values = try decoder.container(keyedBy: CodingKeys.self)
        self.init()
        func value<T: Decodable>(_ key: CodingKeys, _ normal: T) throws -> T {
            try values.decodeIfPresent(T.self, forKey: key) ?? normal
        }
        chute = try value(.chute, [])
        places = try value(.places, [:])
        deletedCount = try value(.deletedCount, 0)
        deletedBytes = try value(.deletedBytes, 0)
        smaller = try value(.smaller, [:])
        shrunkCount = try value(.shrunkCount, 0)
        shrunkBefore = try value(.shrunkBefore, 0)
        shrunkAfter = try value(.shrunkAfter, 0)
        notSimilar = try value(.notSimilar, [])
        pickedFrames = try value(.pickedFrames, [:])
        made = try value(.made, [:])
        // Version 1.7 only wrote down pairs.
        for pair in smaller.values where pair.isCopyGone != true {
            if let copy = pair.copy, made[copy] == nil { made[copy] = Made(before: pair.before, after: pair.after) }
        }
        queued = Set(chute)
        indexGroups()
    }
}
