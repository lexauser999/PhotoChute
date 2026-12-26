import Foundation

/// What is remembered between launches: the chute, what was kept, and totals of what was deleted.
/// Nothing here touches the photo library.
struct ReviewState: Codable, Equatable {
    /// A smaller copy that was saved while its original still exists.
    struct Smaller: Codable, Equatable {
        let before: Int64
        let after: Int64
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

    private enum CodingKeys: String, CodingKey {
        case chute, places, deletedCount, deletedBytes, smaller, shrunkCount, shrunkBefore, shrunkAfter
        case notSimilar, pickedFrames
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
        }
    }

    mutating func setReviewed(_ isReviewed: Bool, _ ids: some Sequence<String>) {
        if isReviewed { reviewed.formUnion(ids) } else { reviewed.subtract(ids) }
    }

    /// Turns the date an older version kept for a month into the items it stood for.
    /// Does nothing for months that aren't in the library right now.
    mutating func adopt(_ month: Month, _ items: [(id: String, date: Date?)]) {
        guard let place = places[month.key], !items.isEmpty else { return }
        reviewed.formUnion(items.filter { ($0.date ?? .distantFuture) <= place }.map(\.id))
        places[month.key] = nil
    }

    // MARK: Smaller copies

    mutating func addSmaller(_ id: String, before: Int64, after: Int64) {
        smaller[id] = Smaller(before: before, after: after)
    }

    var savedBytes: Int64 { max(0, shrunkBefore - shrunkAfter) }

    /// What emptying the chute would add to that.
    var waiting: (count: Int, bytes: Int64) {
        let found = smaller.filter { queued.contains($0.key) }.values
        return (found.count, found.reduce(0) { $0 + max(0, $1.before - $1.after) })
    }

    // MARK: Similar photos and bursts

    mutating func setNotSimilar(_ ids: [String]) { if !isNotSimilar(ids) { notSimilar.append(ids) } }

    /// Also true for what is left of such a group.
    func isNotSimilar(_ ids: [String]) -> Bool {
        notSimilar.contains { group in ids.allSatisfy(group.contains) }
    }

    mutating func takeBackNotSimilar(_ ids: [String]) { notSimilar.removeAll { $0 == ids } }

    mutating func setPicked(_ ids: [String]?, in burst: String) { pickedFrames[burst] = ids }

    // MARK: Deleting

    /// Drops items that have just been deleted from the library. `sizes` may lack some.
    mutating func markDeleted(_ ids: [String], sizes: [String: Int64] = [:]) {
        for id in ids {
            if let pair = smaller.removeValue(forKey: id) {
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
        for id in ids {
            guard let pair = smaller.removeValue(forKey: id) else { continue }
            shrunkCount += 1
            shrunkBefore += pair.before
            shrunkAfter += pair.after
        }
        queued.subtract(gone)
        reviewed.subtract(gone)
        chute.removeAll { gone.contains($0) }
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
        queued = Set(chute)
    }
}
