import Foundation

/// Everything the app remembers, in one file. Photos themselves are never in it.
struct Backup: Codable {
    enum Problem: Error { case newer }

    private static let edition = 1

    let edition: Int
    let created: Date
    private let state: ReviewState
    /// Kept items and what they look like from outside.
    private let kept: [String: String]
    /// The same for everything else that is mentioned.
    private let others: [String: String]

    init(_ state: ReviewState, created: Date = Date(), mark: (String) -> String?) {
        edition = Self.edition
        self.created = created
        self.state = state
        kept = Dictionary(uniqueKeysWithValues: state.reviewed.map { ($0, mark($0) ?? "") })
        let rest = Self.ids(in: state).subtracting(state.reviewed)
        others = Dictionary(uniqueKeysWithValues: rest.map { ($0, mark($0) ?? "") })
    }

    /// Everything that a state mentions.
    static func ids(in state: ReviewState) -> Set<String> {
        state.known.union(state.reviewed).union(state.notSimilar.joined()).union(state.pickedFrames.values.joined())
    }

    var data: Data {
        get throws {
            let encoder = JSONEncoder()
            encoder.outputFormatting = .sortedKeys
            return try encoder.encode(self)
        }
    }

    static func read(_ data: Data) throws -> Backup {
        struct Head: Decodable { let edition: Int }
        guard try JSONDecoder().decode(Head.self, from: data).edition <= edition else { throw Problem.newer }
        return try JSONDecoder().decode(Backup.self, from: data)
    }

    /// Every item it mentions.
    var ids: [String] { Array(kept.keys) + Array(others.keys) }

    /// Identifiers only hold on one iPhone and until the library is set up again. Then items are found by their marks.
    /// `library` has all marks of this library.
    func state(exists: (String) -> Bool, library: [(id: String, mark: String)]) -> (state: ReviewState, missing: Int) {
        var names: [String: String] = [:]
        var lost: [(id: String, mark: String)] = []
        for (id, mark) in kept.merging(others, uniquingKeysWith: { first, _ in first }) {
            if exists(id) { names[id] = id } else { lost.append((id, mark)) }
        }
        if !lost.isEmpty {
            var byMark: [String: String?] = [:]
            // Two that look the same from outside can't be told apart, and guessing could put the wrong one in the trash.
            for entry in library { byMark[entry.mark] = byMark[entry.mark] == nil ? .some(entry.id) : .some(nil) }
            let twice = Dictionary(grouping: lost, by: \.mark).filter { $0.value.count > 1 }
            for entry in lost where !entry.mark.isEmpty && twice[entry.mark] == nil {
                if let found = byMark[entry.mark] ?? nil { names[entry.id] = found }
            }
        }
        var all = state
        all.setReviewed(true, kept.keys)
        return (all.renamed { names[$0] }, kept.count + others.count - names.count)
    }

    /// What stays the same when a library moves to another iPhone.
    static func mark(date: Date?, width: Int, height: Int, isVideo: Bool, seconds: Double) -> String? {
        guard let date else { return nil }
        let time = Int64((date.timeIntervalSince1970 * 1000).rounded())
        return "\(time) \(width)x\(height)" + (isVideo ? " \(Int((seconds * 10).rounded()))" : "")
    }
}
