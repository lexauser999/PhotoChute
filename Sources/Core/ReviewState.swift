import Foundation

/// Every decision made so far, keyed by PhotoKit local identifier.
/// Nothing here touches the photo library.
struct ReviewState: Codable, Equatable {
    static let historyLimit = 500

    private(set) var kept: Set<String> = []
    /// Oldest first.
    private(set) var chute: [String] = []
    /// Reviewed items, most recent last, for undo.
    private(set) var history: [String] = []
    /// How many items have been deleted through the chute so far, and roughly how large they were.
    private(set) var deletedCount = 0
    private(set) var deletedBytes: Int64 = 0
    /// Same content as `chute`, for fast lookup. Not saved.
    private var queued: Set<String> = []

    private enum CodingKeys: String, CodingKey { case kept, chute, history, deletedCount, deletedBytes }

    func decision(for id: String) -> Decision? {
        if queued.contains(id) { return .chute }
        return kept.contains(id) ? .keep : nil
    }

    /// `nil` makes an item unreviewed again.
    mutating func set(_ decision: Decision?, for id: String) {
        if self.decision(for: id) != nil {
            kept.remove(id)
            if queued.remove(id) != nil { chute.removeAll { $0 == id } }
            history.removeAll { $0 == id }
        }
        guard let decision else { return }
        switch decision {
        case .keep: kept.insert(id)
        case .chute:
            chute.append(id)
            queued.insert(id)
        }
        history.append(id)
        if history.count > Self.historyLimit {
            history.removeFirst(history.count - Self.historyLimit)
        }
    }

    /// Drops items that have just been deleted from the library.
    mutating func markDeleted(_ ids: [String], bytes: Int64 = 0) {
        deletedCount += ids.count
        deletedBytes += bytes
        let gone = Set(ids)
        kept.subtract(gone)
        queued.subtract(gone)
        chute.removeAll { gone.contains($0) }
        history.removeAll { gone.contains($0) }
    }
}

extension ReviewState {
    /// Every field may be missing, so files saved by older versions still load.
    init(from decoder: Decoder) throws {
        let values = try decoder.container(keyedBy: CodingKeys.self)
        self.init()
        kept = try values.decodeIfPresent(Set<String>.self, forKey: .kept) ?? []
        chute = try values.decodeIfPresent([String].self, forKey: .chute) ?? []
        history = try values.decodeIfPresent([String].self, forKey: .history) ?? []
        deletedCount = try values.decodeIfPresent(Int.self, forKey: .deletedCount) ?? 0
        deletedBytes = try values.decodeIfPresent(Int64.self, forKey: .deletedBytes) ?? 0
        queued = Set(chute)
    }
}
