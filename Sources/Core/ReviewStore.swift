import Foundation

/// Reads and writes `ReviewState`: one small JSON file, and a list of kept items next to it.
struct ReviewStore {
    let url: URL
    var reviewedURL: URL { url.deletingLastPathComponent().appendingPathComponent("reviewed.txt") }

    static var standard: ReviewStore {
        let folder = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        return ReviewStore(url: folder.appendingPathComponent("review.json"))
    }

    /// `recovered` is true when a saved file existed but could not be read.
    /// That file is moved aside instead of being overwritten.
    func load() -> (state: ReviewState, recovered: Bool) {
        var state = ReviewState()
        var recovered = false
        if FileManager.default.fileExists(atPath: url.path) {
            do {
                state = try JSONDecoder().decode(ReviewState.self, from: Data(contentsOf: url))
            } catch {
                // Named by time, so an earlier backup is never replaced.
                let backup = url.appendingPathExtension("unreadable-\(Int(Date().timeIntervalSince1970))")
                try? FileManager.default.moveItem(at: url, to: backup)
                recovered = true
            }
        }
        if let data = try? Data(contentsOf: reviewedURL) { state.readReviewed(data) }
        return (state, recovered)
    }

    /// The list of kept items is only written when asked, since it can hold tens of thousands.
    func save(_ state: ReviewState, withReviewed: Bool = true) throws {
        try FileManager.default.createDirectory(
            at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        // First, so that a month's old date is never gone before the items it stood for are saved.
        if withReviewed { try state.reviewedData.write(to: reviewedURL, options: .atomic) }
        try JSONEncoder().encode(state).write(to: url, options: .atomic)
    }

    func erase() {
        try? FileManager.default.removeItem(at: url)
        try? FileManager.default.removeItem(at: reviewedURL)
    }
}
