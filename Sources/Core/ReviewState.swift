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

    var decided: Set<String> { kept.union(chute) }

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

    /// Drops photos that have been deleted from the library.
    mutating func forget(_ ids: [String]) {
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
