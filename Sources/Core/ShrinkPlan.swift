import Foundation

/// What decides how much smaller a video can get.
struct VideoFacts: Equatable {
    /// As stored, before it is turned upright.
    var width: Int
    var height: Int
    var framesPerSecond: Double
    var seconds: Double
    var bytes: Int64
    /// Sound and everything else that is copied unchanged, in bits per second.
    var otherRate: Double = 0
    /// Everything the library keeps for it, such as the version before an edit. `bytes` is only what is on screen.
    var total: Int64?
}

struct ShrinkPlan: Equatable, Identifiable {
    enum Level: String, CaseIterable, Codable { case light, balanced, strong }

    let level: Level
    let width: Int
    let height: Int
    let bitrate: Int
    /// An estimate. Calm videos often come out smaller.
    let bytes: Int64
    var id: Level { level }

    /// Only plans that save at least a fifth. A video that is already compact gets none,
    /// because squeezing it again would mostly cost quality.
    static func all(for facts: VideoFacts) -> [ShrinkPlan] {
        // A damaged file can have no proper length.
        guard facts.seconds.isFinite, facts.seconds > 0, facts.width > 1, facts.height > 1 else { return [] }
        var plans: [ShrinkPlan] = []
        for level in Level.allCases {
            let short = Double(min(facts.width, facts.height))
            // Bits per second for a 1080p video with 30 frames, and the longest allowed short side.
            let (base, limit): (Double, Double) = {
                switch level {
                case .light: return (5_500_000, .infinity)
                case .balanced: return (3_200_000, 1080)
                case .strong: return (3_200_000, 720)
                }
            }()
            let scale = min(1, limit / max(1, short))
            // The encoder needs even sizes.
            let width = Int((Double(facts.width) * scale / 2).rounded()) * 2
            let height = Int((Double(facts.height) * scale / 2).rounded()) * 2
            let load = Double(width * height) * max(1, facts.framesPerSecond) / (1920 * 1080 * 30)
            // Larger pictures need fewer bits for each pixel.
            let bitrate = base * pow(load, 0.75)
            let bytes = Int64((bitrate + facts.otherRate) * facts.seconds / 8)
            guard Double(bytes) <= 0.8 * Double(facts.bytes), bytes < plans.last?.bytes ?? .max else { continue }
            plans.append(ShrinkPlan(level: level, width: width, height: height, bitrate: Int(bitrate), bytes: bytes))
        }
        return plans
    }

    /// The level someone asked for, or a gentler one if the file turned out different than expected.
    /// Never a stronger one, because the original goes to the trash afterwards.
    static func plan(_ level: Level, for facts: VideoFacts) -> ShrinkPlan? {
        let order = Level.allCases
        return all(for: facts).last { order.firstIndex(of: $0.level)! <= order.firstIndex(of: level)! }
    }
}

/// What there is to say about one video and its size.
struct ShrinkState: Equatable {
    enum Kind: String, CaseIterable { case open, made, nothing }

    /// The size it was made from, if this is a smaller copy.
    var madeFrom: Int64?
    /// This is an original whose smaller copy exists.
    var hasCopy = false
    /// Slow motion, for instance, would lose its effect.
    var isPossible = true
    /// About how much the strongest choice would save. Nil if it isn't worth it.
    var canSave: Int64?

    init(facts: VideoFacts?, madeFrom: Int64? = nil, hasCopy: Bool = false, isPossible: Bool = true) {
        self.madeFrom = madeFrom
        self.hasCopy = hasCopy
        self.isPossible = isPossible
        if isPossible, !hasCopy, let facts, let least = ShrinkPlan.all(for: facts).last {
            // An edited video keeps its first version too, and both go.
            canSave = max(facts.bytes, facts.total ?? 0) - least.bytes
        }
    }

    var kind: Kind { madeFrom != nil || hasCopy ? .made : canSave != nil ? .open : .nothing }
}
