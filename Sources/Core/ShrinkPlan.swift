import Foundation

/// What decides how much smaller a video can get.
struct VideoFacts: Equatable, Codable {
    /// Something a copy would lose, that has to be said before.
    enum Loss: String, Codable, CaseIterable {
        /// Recorded for editing. A copy looks the same, but has less in reserve.
        case proRes
        /// Subtitles or chapters, which don't fit into the copy.
        case texts
    }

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
    var losses: Set<Loss> = []

    /// A damaged file can have no proper length.
    var isUsable: Bool { seconds.isFinite && seconds > 0 && width > 1 && height > 1 }
    var shortSide: Int { min(width, height) }
    /// What the original takes up as a whole.
    var whole: Int64 { max(bytes, total ?? 0) }
    /// How much there is to encode, in seconds of ordinary 1080p.
    var work: Double { seconds.isFinite ? seconds * Double(width * height) * max(1, framesPerSecond) / ShrinkPlan.usualLoad : 0 }
}

/// What someone wants from a smaller video.
enum Goal: String, CaseIterable, Codable {
    /// As small as possible while it looks the same.
    case best
    /// Keeps the resolution and may be a little softer.
    case smaller
    /// For videos that are larger than that.
    case hd

    /// Versions before 1.9 had three fixed levels.
    init(from decoder: Decoder) throws {
        let name = try decoder.singleValueContainer().decode(String.self)
        switch name {
        case "light": self = .best
        case "balanced": self = .smaller
        case "strong": self = .hd
        default:
            guard let goal = Goal(rawValue: name) else {
                throw DecodingError.dataCorrupted(.init(codingPath: decoder.codingPath, debugDescription: name))
            }
            self = goal
        }
    }
}

/// One way of making a video smaller.
struct ShrinkPlan: Equatable, Identifiable {
    /// 1080p with 30 frames each second.
    static let usualLoad = 1920.0 * 1080 * 30
    /// Millions of bits each second for that, from hardly any to more than most videos need.
    static let rungs = [1.1, 1.6, 2.2, 3.0, 4.0, 5.5, 7.5, 10]
    /// The other way, if the encoder can: the same quality everywhere, and as much room as that takes.
    static let qualities = [0.4, 0.45, 0.5, 0.55, 0.6, 0.65, 0.7, 0.8]
    /// Less than this isn't worth a new file.
    static let leastSaving = 0.15

    let goal: Goal
    let width: Int
    let height: Int
    /// The step it stands on, whatever the size and number of frames.
    let base: Double
    let bitrate: Int
    /// If the encoder is to keep to a quality instead of a number of bits.
    let quality: Double?
    /// How much of the file the copy will take. An estimate until a part of the video was tried.
    let bytes: Int64
    /// How well the tried part matched the original. Nil if nobody has looked.
    var score: Double?

    var id: Goal { goal }
    /// What the copy has to reach in the end.
    var least: Double? { score.map { Match.least(goal, tried: $0) } }

    /// `rate` is what the tried part really took, in bits per second.
    init?(_ goal: Goal, base: Double, quality: Double? = nil, facts: VideoFacts, rate: Double? = nil, score: Double? = nil) {
        guard facts.isUsable else { return nil }
        // Only for videos that get noticeably smaller by it.
        if goal == .hd, facts.shortSide < 1300 { return nil }
        let scale = goal == .hd ? 1080 / Double(facts.shortSide) : 1
        // The encoder needs even sizes.
        width = Int((Double(facts.width) * scale / 2).rounded()) * 2
        height = Int((Double(facts.height) * scale / 2).rounded()) * 2
        let load = Double(width * height) * max(1, facts.framesPerSecond) / Self.usualLoad
        // Larger pictures need fewer bits for each pixel.
        let bitrate = base * 1_000_000 * pow(load, 0.75)
        self.goal = goal
        self.base = base
        self.bitrate = Int(bitrate)
        self.quality = quality
        self.score = score
        bytes = Int64(((rate ?? bitrate) + facts.otherRate) * facts.seconds / 8)
    }

    /// What the picture alone takes, in bits per second.
    func pictureRate(_ facts: VideoFacts) -> Double { max(0, Double(bytes) * 8 / facts.seconds - facts.otherRate) }

    /// The same with a little more room, if that still saves enough.
    func better(for facts: VideoFacts) -> ShrinkPlan? {
        if let quality {
            guard let next = Self.qualities.first(where: { $0 > quality + 0.01 }) else { return nil }
            // On real videos, each of these steps took about that much more.
            return ShrinkPlan(goal, base: base, quality: next, facts: facts, rate: pictureRate(facts) * 1.4, score: score)
                .flatMap { $0.isWorthIt(for: facts) ? $0 : nil }
        }
        guard let next = Self.rungs.first(where: { $0 > base * 1.05 }) else { return nil }
        let rate = pictureRate(facts) * pow(next / base, 0.9)
        return ShrinkPlan(goal, base: next, facts: facts, rate: rate, score: score).flatMap { $0.isWorthIt(for: facts) ? $0 : nil }
    }

    func isWorthIt(for facts: VideoFacts) -> Bool { Double(bytes) <= (1 - Self.leastSaving - 0.05) * Double(facts.bytes) }

    /// What usually comes out, for videos nobody has looked at yet.
    static func usual(for facts: VideoFacts) -> [ShrinkPlan] {
        let isLarge = facts.shortSide >= 1300
        let bases: [Goal: Double] = [.best: isLarge ? 5 : 5.5, .smaller: isLarge ? 2.4 : 4, .hd: 3]
        return worthwhile(Goal.allCases.compactMap { ShrinkPlan($0, base: bases[$0]!, facts: facts) }, for: facts)
    }

    static func usual(_ goal: Goal, for facts: VideoFacts) -> ShrinkPlan? { usual(for: facts).first { $0.goal == goal } }

    /// Every one of them has to save something, and more than the one before it.
    static func worthwhile(_ plans: [ShrinkPlan], for facts: VideoFacts) -> [ShrinkPlan] {
        plans.reduce(into: []) { found, plan in
            guard plan.isWorthIt(for: facts) else { return }
            if let last = found.last, Double(plan.bytes) > 0.93 * Double(last.bytes) { return }
            found.append(plan)
        }
    }
}

/// What came out of trying a few short pieces of one video.
struct ShrinkCheck: Codable, Equatable {
    struct Choice: Codable, Equatable {
        let goal: Goal
        let base: Double
        let score: Double
        /// What the pieces took, in bits per second.
        let rate: Double
        var quality: Double?
    }

    /// Empty if even the gentlest way could be seen.
    let choices: [Choice]

    func plans(for facts: VideoFacts) -> [ShrinkPlan] {
        ShrinkPlan.worthwhile(Goal.allCases.compactMap { goal in
            choices.first { $0.goal == goal }.flatMap {
                ShrinkPlan(goal, base: $0.base, quality: $0.quality, facts: facts, rate: $0.rate, score: $0.score)
            }
        }, for: facts)
    }

    /// The smallest step that is good enough, with as few tries as possible. A step above a good one is always better.
    static func least(of rungs: [Double], isGood: (Double) async throws -> Bool) async rethrows -> Double? {
        var (low, high) = (0, rungs.count)
        while low < high {
            let middle = (low + high) / 2
            if try await isGood(rungs[middle]) { high = middle } else { low = middle + 1 }
        }
        return low < rungs.count ? rungs[low] : nil
    }
}

/// What to do with an item so that it takes up less space.
enum ShrinkWork: Equatable, Codable {
    /// With what is known about it already, so nobody has to look twice.
    case video(Goal, ShrinkCheck.Choice?)
    /// A video as it is shown now, without what an edit left over.
    case visible
    /// A Live Photo without its movement.
    case still

    private enum Names: String, CodingKey { case video, visible, still }
    private enum Parts: String, CodingKey { case goal = "_0", choice = "_1" }

    /// Also reads what version 1.8 wrote.
    init(from decoder: Decoder) throws {
        let values = try decoder.container(keyedBy: Names.self)
        if values.contains(.still) {
            self = .still
        } else if values.contains(.visible) {
            self = .visible
        } else {
            let parts = try values.nestedContainer(keyedBy: Parts.self, forKey: .video)
            self = .video(try parts.decode(Goal.self, forKey: .goal), try? parts.decodeIfPresent(ShrinkCheck.Choice.self, forKey: .choice))
        }
    }

    func encode(to encoder: Encoder) throws {
        var values = encoder.container(keyedBy: Names.self)
        switch self {
        case .still: try values.encode(true, forKey: .still)
        case .visible: try values.encode(true, forKey: .visible)
        case .video(let goal, let choice):
            var parts = values.nestedContainer(keyedBy: Parts.self, forKey: .video)
            try parts.encode(goal, forKey: .goal)
            try parts.encodeIfPresent(choice, forKey: .choice)
        }
    }
}

/// What there is to say about one video and its size.
struct ShrinkState: Equatable {
    enum Kind: String, CaseIterable { case lots, some, compact, made, impossible }

    /// The size it was made from, if this is a smaller copy.
    var madeFrom: Int64?
    /// This is an original whose smaller copy exists.
    var hasCopy = false
    /// Slow motion, for instance, would lose its effect.
    var isPossible = true
    /// About how much would be saved. Nil if it isn't worth it.
    var canSave: Int64?
    /// Whether that comes from looking at the video, and not only at its numbers.
    var isChecked = false
    /// The part of the file that would be saved.
    private(set) var share = 0.0

    init(facts: VideoFacts?, check: ShrinkCheck? = nil, madeFrom: Int64? = nil, hasCopy: Bool = false, isPossible: Bool = true) {
        self.madeFrom = madeFrom
        self.hasCopy = hasCopy
        self.isPossible = isPossible
        isChecked = check != nil
        // Making a copy smaller once more would mostly cost quality.
        guard isPossible, !hasCopy, madeFrom == nil, let facts, facts.whole > 0 else { return }
        let plans = check?.plans(for: facts) ?? ShrinkPlan.usual(for: facts)
        // What is suggested, and not the most there could be.
        // Losing resolution only counts if it hardly shows.
        let usable = plans.filter { $0.goal != .hd || ($0.score ?? 0) >= Match.slightlySofter }
        guard let plan = usable.first(where: { $0.goal == .smaller }) ?? usable.first else { return }
        let saving = facts.whole - plan.bytes
        canSave = saving
        share = Double(saving) / Double(facts.whole)
    }

    var kind: Kind {
        if madeFrom != nil || hasCopy { return .made }
        guard isPossible else { return .impossible }
        return canSave == nil ? .compact : share >= 0.5 ? .lots : .some
    }
}
