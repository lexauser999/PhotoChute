import Foundation

/// What is remembered between launches: the chute, and totals of what was deleted.
/// Kept photos are not recorded, so every review starts from the beginning.
/// Nothing here touches the photo library.
struct ReviewState: Codable, Equatable {
    /// PhotoKit local identifiers, oldest first.
    private(set) var chute: [String] = []
    /// How many items have been deleted through the chute so far, and roughly how large they were.
    private(set) var deletedCount = 0
    private(set) var deletedBytes: Int64 = 0
    /// Same content as `chute`, for fast lookup. Not saved.
    private var queued: Set<String> = []

    private enum CodingKeys: String, CodingKey { case chute, deletedCount, deletedBytes }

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
        deletedCount = try values.decodeIfPresent(Int.self, forKey: .deletedCount) ?? 0
        deletedBytes = try values.decodeIfPresent(Int64.self, forKey: .deletedBytes) ?? 0
        queued = Set(chute)
    }
}
