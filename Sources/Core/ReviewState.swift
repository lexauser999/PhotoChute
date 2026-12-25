import Foundation

/// Every decision made so far, keyed by PhotoKit local identifier.
/// Nothing here touches the photo library.
struct ReviewState: Codable, Equatable {
    static let historyLimit = 500

    private(set) var kept: Set<String> = []
    /// Oldest first.
    private(set) var chute: [String] = []
    /// Reviewed photos, most recent last, for undo.
    private(set) var history: [String] = []
    /// How many photos have been deleted through the chute so far.
    private(set) var deletedCount = 0

    func isDecided(_ id: String) -> Bool { kept.contains(id) || chute.contains(id) }

    mutating func keep(_ id: String) {
        clearDecision(id)
        kept.insert(id)
        remember(id)
    }

    mutating func queue(_ id: String) {
        clearDecision(id)
        chute.append(id)
        remember(id)
    }

    /// Makes a photo unreviewed again. Used by undo and by "put back" in the chute.
    mutating func clearDecision(_ id: String) {
        kept.remove(id)
        chute.removeAll { $0 == id }
        history.removeAll { $0 == id }
    }

    /// Drops photos that have just been deleted from the library.
    mutating func markDeleted(_ ids: [String]) {
        deletedCount += ids.count
        let gone = Set(ids)
        kept.subtract(gone)
        chute.removeAll { gone.contains($0) }
        history.removeAll { gone.contains($0) }
    }

    private mutating func remember(_ id: String) {
        history.append(id)
        if history.count > Self.historyLimit {
            history.removeFirst(history.count - Self.historyLimit)
        }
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
    }
}
