import AVFoundation

/// Makes a few short pieces of a video smaller and compares them with the original, to find out how far it can go
/// before anyone would see it. The finished copy is compared the same way.
struct VideoTrial {
    /// The pieces as they were, one after another.
    let original: AVAsset
    /// The same in smaller, for each way that is offered.
    let copies: [Goal: URL]
    let check: ShrinkCheck

    /// How long each piece is, in seconds.
    static let length = 1.2

    /// Where the pieces come from. A short video is tried as a whole.
    static func places(in seconds: Double) -> [ClosedRange<Double>] {
        let count = seconds < 60 ? 3 : seconds < 600 ? 4 : 6
        guard seconds > 1.5 * length * Double(count) else { return [0...seconds] }
        return (0..<count).map { index in
            // Neither the very beginning nor the very end, where people start and stop recording.
            let start = (0.12 + 0.76 * Double(index) / Double(count - 1)) * seconds - length / 2
            return start...start + length
        }
    }

    /// Everything is written into `folder`, which belongs to the caller.
    static func run(
        _ asset: AVAsset, facts: VideoFacts, goals: [Goal], in folder: URL, progress: @escaping @Sendable (Double) -> Void
    ) async throws -> VideoTrial {
        guard facts.isUsable, let picture = try await asset.loadTracks(withMediaType: .video).first else {
            throw VideoShrinker.Failure.noPicture
        }
        let places = places(in: facts.seconds)
        let reel = AVMutableComposition()
        guard let track = reel.addMutableTrack(withMediaType: .video, preferredTrackID: kCMPersistentTrackID_Invalid) else {
            throw VideoShrinker.Failure.noPicture
        }
        let whole = try await picture.load(.timeRange)
        for place in places {
            let range = CMTimeRange(
                start: whole.start + CMTime(seconds: place.lowerBound, preferredTimescale: 600),
                duration: CMTime(seconds: place.upperBound - place.lowerBound, preferredTimescale: 600)
            ).intersection(whole)
            try track.insertTimeRange(range, of: picture, at: reel.duration)
        }
        track.preferredTransform = try await picture.load(.preferredTransform)
        var pieces = facts
        pieces.seconds = reel.duration.seconds
        pieces.otherRate = 0
        guard pieces.isUsable else { throw VideoShrinker.Failure.noPicture }

        let grid = Match.grid(width: facts.width, height: facts.height)
        let shown = try await Reading(reel, grid: grid)
        // Nine or so of each piece say enough.
        let step = max(1, Int((facts.framesPerSecond * Self.length / 9).rounded()))
        let before = try await shown.pictures(in: nil, step: step)
        guard !before.isEmpty else { throw VideoShrinker.Failure.noPicture }

        var tried: [String: Tried] = [:]
        func attempt(_ plan: ShrinkPlan) async throws -> Tried {
            let name = "\(plan.width)-\(plan.base)"
            if let old = tried[name] { return old }
            let url = folder.appendingPathComponent("piece-\(name).mov")
            // Two or three tries are usual. It never runs backwards, and never claims to be done.
            let done = Double(tried.count)
            try await VideoShrinker.write(reel, facts: pieces, plan: plan, to: url, type: .mov, extras: .none) { value in
                progress(1 - pow(0.7, done + 0.9 * value))
            }
            let after = try await Reading(AVURLAsset(url: url), grid: grid).pictures(in: nil, like: before)
            let new = Tried(
                url: url, score: Match.score(pairs(before, after, rate: facts.framesPerSecond)),
                rate: Double(size(url)) * 8 / pieces.seconds)
            tried[name] = new
            return new
        }

        var choices: [ShrinkCheck.Choice] = []
        var copies: [Goal: URL] = [:]
        func take(_ plan: ShrinkPlan) async throws {
            let result = try await attempt(plan)
            choices.append(ShrinkCheck.Choice(goal: plan.goal, base: plan.base, score: result.score, rate: result.rate))
            copies[plan.goal] = result.url
        }
        // The softer one first, because the better one can't be below it.
        for goal in [Goal.smaller, .best] where goals.contains(goal) {
            let start = choices.last?.base ?? 0
            let plans = ShrinkPlan.rungs.filter { $0 >= start }.compactMap { ShrinkPlan(goal, base: $0, facts: facts) }
                .filter { $0.isWorthIt(for: facts) }
            let least = try await ShrinkCheck.least(of: plans.map(\.base)) { base in
                try await attempt(plans.first { $0.base == base }!).score >= Match.wanted(goal)
            }
            if let plan = plans.first(where: { $0.base == least }) { try await take(plan) }
        }
        if goals.contains(.hd), let plan = ShrinkPlan(.hd, base: 3, facts: facts) { try await take(plan) }
        for (_, old) in tried where !copies.values.contains(old.url) { try? FileManager.default.removeItem(at: old.url) }
        return VideoTrial(original: reel, copies: copies, check: ShrinkCheck(choices: choices))
    }

    private struct Tried {
        let url: URL
        let score: Double
        let rate: Double
    }

    private static func size(_ url: URL) -> Int64 {
        (try? FileManager.default.attributesOfItem(atPath: url.path)[.size] as? Int64) ?? 0
    }

    // MARK: The whole copy

    /// How well a finished copy matches, judged at moments all over it. Throws if a part of it is missing.
    static func score(_ copy: AVAsset, of original: AVAsset, facts: VideoFacts) async throws -> Double {
        let count = max(1, min(12, Int(facts.seconds / 0.5)))
        let grid = Match.grid(width: facts.width, height: facts.height)
        let (old, new) = (try await Reading(original, grid: grid), try await Reading(copy, grid: grid))
        var all: [[(Match.Picture, Match.Picture)]] = []
        for index in 0..<count {
            try Task.checkCancellation()
            let start = (Double(index) + 0.5) / Double(count) * facts.seconds
            // Some pictures get more room than others, so a few in a row are fairer than one.
            let range = CMTimeRange(
                start: CMTime(seconds: start, preferredTimescale: 600),
                duration: CMTime(seconds: 3.5 / max(1, facts.framesPerSecond), preferredTimescale: 6000))
            let before = try await old.pictures(in: range)
            // Nothing to see at that moment, for instance because the picture ends before the sound.
            guard !before.isEmpty else { continue }
            let found = pairs(before, try await new.pictures(in: range), rate: facts.framesPerSecond)
            guard !found.isEmpty else { throw VideoShrinker.Failure.incomplete }
            all.append(found)
        }
        guard !all.isEmpty else { throw VideoShrinker.Failure.incomplete }
        return Match.score(Array(all.joined()))
    }

    /// Pictures that are shown at the same time.
    private static func pairs(
        _ before: [Reading.Shown], _ after: [Reading.Shown], rate: Double
    ) -> [(Match.Picture, Match.Picture)] {
        let near = 0.5 / max(1, rate)
        var place = 0
        return before.compactMap { old in
            while place + 1 < after.count, abs(after[place + 1].time - old.time) <= abs(after[place].time - old.time) { place += 1 }
            guard after.indices.contains(place), abs(after[place].time - old.time) < near else { return nil }
            return (old.picture, after[place].picture)
        }
    }
}

/// Reads single pictures of a video, already made small enough to compare them.
private struct Reading: @unchecked Sendable {
    struct Shown {
        let time: Double
        let picture: Match.Picture
    }

    private let asset: AVAsset
    private let track: AVAssetTrack
    private let isDeep: Bool
    private let grid: Match.Size

    init(_ asset: AVAsset, grid: Match.Size) async throws {
        guard let track = try await asset.loadTracks(withMediaType: .video).first else { throw VideoShrinker.Failure.incomplete }
        self.asset = asset
        self.track = track
        self.grid = grid
        isDeep = VideoShrinker.isDeep(try await track.load(.formatDescriptions).first)
    }

    /// Every one, or every so many, or only those that are shown at the same time as others.
    func pictures(in range: CMTimeRange?, step: Int = 1, like others: [Shown] = []) async throws -> [Shown] {
        let times = others.map(\.time)
        let stop = VideoShrinker.Flag()
        let queue = DispatchQueue(label: "reading", qos: VideoShrinker.urgency)
        return try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { done in
                // Reading waits for the decoder, which must not hold up anything else.
                queue.async { done.resume(with: Result { try read(range, step, times, stop) }) }
            }
        } onCancel: { stop.set() }
    }

    private func read(_ range: CMTimeRange?, _ step: Int, _ times: [Double], _ stop: VideoShrinker.Flag) throws -> [Shown] {
        let reader = try AVAssetReader(asset: asset)
        let output = AVAssetReaderTrackOutput(track: track, outputSettings: [
            kCVPixelBufferPixelFormatTypeKey as String: VideoShrinker.format(isDeep: isDeep),
        ])
        output.alwaysCopiesSampleData = false
        guard reader.canAdd(output) else { throw VideoShrinker.Failure.incomplete }
        reader.add(output)
        if let range { reader.timeRange = range }
        guard reader.startReading() else { throw reader.error ?? VideoShrinker.Failure.incomplete }
        var found: [Shown] = []
        var index = 0
        var next = 0
        while !stop.isSet {
            let hasMore: Bool = autoreleasepool {
                guard let sample = output.copyNextSampleBuffer() else { return false }
                guard let buffer = CMSampleBufferGetImageBuffer(sample) else { return true }
                let time = CMSampleBufferGetPresentationTimeStamp(sample).seconds
                while next < times.count, times[next] < time - 0.004 { next += 1 }
                let isWanted = times.isEmpty ? index % step == 0 : next < times.count && abs(times[next] - time) <= 0.004
                if isWanted, let picture = picture(buffer) { found.append(Shown(time: time, picture: picture)) }
                index += 1
                return true
            }
            if !hasMore { break }
        }
        if stop.isSet {
            reader.cancelReading()
            throw CancellationError()
        }
        guard reader.status == .completed else { throw reader.error ?? VideoShrinker.Failure.incomplete }
        return found
    }

    private func picture(_ buffer: CVPixelBuffer) -> Match.Picture? {
        CVPixelBufferLockBaseAddress(buffer, .readOnly)
        defer { CVPixelBufferUnlockBaseAddress(buffer, .readOnly) }
        guard let base = CVPixelBufferGetBaseAddressOfPlane(buffer, 0) else { return nil }
        return Match.Picture(
            UnsafeRawPointer(base), width: CVPixelBufferGetWidthOfPlane(buffer, 0), height: CVPixelBufferGetHeightOfPlane(buffer, 0),
            rowBytes: CVPixelBufferGetBytesPerRowOfPlane(buffer, 0), isDeep: isDeep, grid: grid)
    }
}
