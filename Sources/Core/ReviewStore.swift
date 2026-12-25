import Foundation

/// Reads and writes `ReviewState` as one JSON file.
struct ReviewStore {
    let url: URL

    static var standard: ReviewStore {
        let folder = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        return ReviewStore(url: folder.appendingPathComponent("review.json"))
    }

    /// `recovered` is true when a saved file existed but could not be read.
    /// That file is moved aside instead of being overwritten.
    func load() -> (state: ReviewState, recovered: Bool) {
        guard FileManager.default.fileExists(atPath: url.path) else { return (ReviewState(), false) }
        do {
            return (try JSONDecoder().decode(ReviewState.self, from: Data(contentsOf: url)), false)
        } catch {
            // Named by time, so an earlier backup is never replaced.
            let backup = url.appendingPathExtension("unreadable-\(Int(Date().timeIntervalSince1970))")
            try? FileManager.default.moveItem(at: url, to: backup)
            return (ReviewState(), true)
        }
    }

    func save(_ state: ReviewState) throws {
        try FileManager.default.createDirectory(
            at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try JSONEncoder().encode(state).write(to: url, options: .atomic)
    }
}
