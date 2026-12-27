import Foundation

/// iOS sometimes never answers, so everything that waits for it stops waiting at some point.
enum Patience {
    /// How long nothing has been heard.
    final class Quiet: @unchecked Sendable {
        private let lock = NSLock()
        private var seconds = 0.0

        /// There was a sign of life.
        func end() { lock.withLock { seconds = 0 } }
        fileprivate func pass(_ more: Double) -> Double { lock.withLock { seconds += more; return seconds } }
    }

    /// Calls back once nothing was heard for that long. Counted instead of timed, since the app may have been asleep
    /// in between. Cancel it when the answer is there.
    static func watch(_ quiet: Quiet, for seconds: Double, _ onSilence: @escaping @Sendable () -> Void) -> Task<Void, Error> {
        let limit = seconds * scale
        let step = min(1, limit / 4)
        return Task {
            while true {
                try await Task.sleep(nanoseconds: UInt64(step * 1_000_000_000))
                if quiet.pass(step) >= limit { return onSilence() }
            }
        }
    }

    #if DEBUG
    // For the UI tests, which play an iOS that doesn't answer and an iPhone that is full.

    static let scale = CommandLine.arguments.contains("-impatient") ? 0.1 : 1

    enum Request: String { case videos = "-silentVideos", pictures = "-silentPictures" }

    private static let lock = NSLock()
    nonisolated(unsafe) private static var asked: [Request: Int] = [:]
    nonisolated(unsafe) private static var hasRoom = !CommandLine.arguments.contains("-full")

    /// The first ones get no answer, as many as the number after the name says.
    static func isSilent(_ request: Request) -> Bool {
        let all = CommandLine.arguments
        guard let place = all.firstIndex(of: request.rawValue), place + 1 < all.count, let count = Int(all[place + 1]) else { return false }
        return lock.withLock {
            asked[request, default: 0] += 1
            return asked[request, default: 0] <= count
        }
    }

    static var isFull: Bool { lock.withLock { !hasRoom } }
    static func makeRoom() { lock.withLock { hasRoom = true } }

    /// The Mac that runs the tests is so busy that hardly anything would be left for work behind the scenes.
    static let isInHurry = CommandLine.arguments.contains("-hurry")

    /// As if iOS ended the app at the worst moment: the copy is in the library, but nobody took note of it.
    static func endAfterSaving() { if CommandLine.arguments.contains("-endAfterSaving") { exit(0) } }
    #else
    static let scale = 1.0
    enum Request { case videos, pictures }
    static func isSilent(_ request: Request) -> Bool { false }
    static func endAfterSaving() {}
    static let isInHurry = false
    #endif
}
