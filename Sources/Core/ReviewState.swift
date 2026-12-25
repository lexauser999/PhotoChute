import Foundation

/// What is remembered between launches: the chute, how far each month was reviewed,
/// and totals of what was deleted. Kept photos are not listed one by one.
/// Nothing here touches the photo library.
struct ReviewState: Codable, Equatable {
    /// PhotoKit local identifiers, oldest first.
    private(set) var chute: [String] = []
    /// Per month, the date of the furthest item decided. A date still works
    /// after that item has been deleted, which an identifier would not.
    private(set) var places: [String: Date] = [:]
    /// How many items have been deleted through the chute so far, and roughly how large they were.
    private(set) var deletedCount = 0
    private(set) var deletedBytes: Int64 = 0
    /// Same content as `chute`, for fast lookup. Not saved.
    private var queued: Set<String> = []

    private enum CodingKeys: String, CodingKey { case chute, places, deletedCount, deletedBytes }

    func isQueued(_ id: String) -> Bool { queued.contains(id) }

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

    mutating func setPlace(_ date: Date?, in month: Month) { places[month.key] = date }

    /// Only moves forward, so looking at the start of a month again loses nothing.
    mutating func reach(_ date: Date, in month: Month) {
        if date > places[month.key] ?? .distantPast { places[month.key] = date }
    }

    /// Drops items that have just been deleted from the library.
    mutating func markDeleted(_ ids: [String], bytes: Int64 = 0) {
        deletedCount += ids.count
        deletedBytes += bytes
        let gone = Set(ids)
        queued.subtract(gone)
        chute.removeAll { gone.contains($0) }
    }
}

extension ReviewState {
    /// Every field may be missing, so files saved by older versions still load.
    /// Those also list kept photos, which are ignored.
    init(from decoder: Decoder) throws {
        let values = try decoder.container(keyedBy: CodingKeys.self)
        self.init()
        chute = try values.decodeIfPresent([String].self, forKey: .chute) ?? []
        places = try values.decodeIfPresent([String: Date].self, forKey: .places) ?? [:]
        deletedCount = try values.decodeIfPresent(Int.self, forKey: .deletedCount) ?? 0
        deletedBytes = try values.decodeIfPresent(Int64.self, forKey: .deletedBytes) ?? 0
        queued = Set(chute)
    }
}
