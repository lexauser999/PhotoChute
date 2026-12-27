import AVFoundation
import VideoToolbox
import XCTest
@testable import ReviewCore

/// Trying pieces, and looking at the finished copy, with Apple's own encoder.
final class VideoTrialTests: XCTestCase {
    private var folder: URL!
    private let movie = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
        .deletingLastPathComponent().appendingPathComponent("UITests/Media/video-big.MOV")
    private let turned = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
        .appendingPathComponent("Media/hdr-turned.mp4")

    override func setUpWithError() throws {
        folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    }

    override func tearDown() { try? FileManager.default.removeItem(at: folder) }

    private func size(_ url: URL) -> Int64 {
        (try? FileManager.default.attributesOfItem(atPath: url.path)[.size] as? Int64) ?? 0
    }

    private func load(_ url: URL) async throws -> (AVURLAsset, VideoFacts) {
        let asset = AVURLAsset(url: url)
        return (asset, try await VideoShrinker.facts(of: asset, bytes: size(url)))
    }

    private var files: [String] { ((try? FileManager.default.contentsOfDirectory(atPath: folder.path)) ?? []).sorted() }

    /// Progress is reported from the encoder's own threads.
    private final class Seen: @unchecked Sendable {
        private let lock = NSLock()
        private var all: [Double] = []
        func add(_ value: Double) { lock.withLock { all.append(value) } }
        var values: [Double] { lock.withLock { all } }
    }

    func testPlaces() {
        XCTAssertEqual(VideoTrial.places(in: 3), [0...3], "A short one is tried as a whole")
        for (seconds, count) in [(20.0, 3), (59, 3), (60, 4), (300, 4), (3600, 6)] {
            let places = VideoTrial.places(in: seconds)
            XCTAssertEqual(places.count, count)
            for (index, place) in places.enumerated() {
                XCTAssertGreaterThan(place.lowerBound, index == 0 ? 0 : places[index - 1].upperBound)
                XCTAssertLessThan(place.upperBound, seconds)
            }
        }
    }

    func testATrialKeepsItsPromises() async throws {
        for url in [movie, turned] {
            let (asset, facts) = try await load(url)
            let seen = Seen()
            let trial = try await VideoTrial.run(asset, facts: facts, goals: Goal.allCases, in: folder) { seen.add($0) }
            print("trial", url.lastPathComponent, trial.check.choices)
            for choice in trial.check.choices {
                XCTAssertGreaterThanOrEqual(choice.score, Match.wanted(choice.goal))
                XCTAssertGreaterThan(choice.rate, 0)
                let piece = try XCTUnwrap(trial.copies[choice.goal])
                XCTAssertGreaterThan(size(piece), 0)
            }
            let bases = trial.check.choices.filter { $0.goal != .hd }.map(\.base)
            XCTAssertEqual(bases, bases.sorted(), "Best quality never has less room than smaller")
            XCTAssertNil(trial.check.choices.first { $0.goal == .hd }, "It isn't larger than 1080p")
            XCTAssertEqual(files.count, Set(trial.copies.values).count, "What isn't offered is thrown away")
            XCTAssertLessThan(seen.values.max() ?? 0, 1)
            for name in files { try FileManager.default.removeItem(at: folder.appendingPathComponent(name)) }
        }
    }

    /// The same measure for a good copy, a bad one, and the video itself.
    func testTheWholeCopyIsCompared() async throws {
        for (url, type) in [(movie, AVFileType.mov), (turned, .mp4)] {
            let (asset, facts) = try await load(url)
            let itself = try await VideoTrial.score(asset, of: asset, facts: facts)
            XCTAssertEqual(itself, 1, accuracy: 0.001)
            var scores: [Double] = []
            for base in [0.1, 0.8, 5.5] {
                let plan = try XCTUnwrap(ShrinkPlan(.smaller, base: base, facts: facts))
                let copy = folder.appendingPathComponent("\(base)").appendingPathExtension(url.pathExtension)
                try await VideoShrinker.write(asset, facts: facts, plan: plan, to: copy, type: type, extras: .all) { _ in }
                scores.append(try await VideoTrial.score(AVURLAsset(url: copy), of: asset, facts: facts))
            }
            print("scores", url.lastPathComponent, scores)
            XCTAssertEqual(scores, scores.sorted())
            XCTAssertLessThan(scores[0], Match.slightlySofter)
        }
    }

    /// The sound goes on, but the picture stops halfway. That must never replace an original.
    func testAnIncompleteCopyIsNoticed() async throws {
        let (asset, facts) = try await load(movie)
        let half = AVMutableComposition()
        let old = try await asset.loadTracks(withMediaType: .video)
        let picture = try XCTUnwrap(old.first)
        let track = try XCTUnwrap(half.addMutableTrack(withMediaType: .video, preferredTrackID: kCMPersistentTrackID_Invalid))
        try track.insertTimeRange(
            CMTimeRange(start: .zero, duration: CMTime(seconds: facts.seconds / 2, preferredTimescale: 600)), of: picture, at: .zero)
        do {
            _ = try await VideoTrial.score(half, of: asset, facts: facts)
            XCTFail("Half of it is missing")
        } catch VideoShrinker.Failure.incomplete {}
        do {
            try await VideoShrinker.verify(half, seconds: facts.seconds)
            XCTFail("It is too short")
        } catch VideoShrinker.Failure.incomplete {}
        try await VideoShrinker.verify(asset, seconds: facts.seconds)
        // Cut off in the middle, as after a crash.
        let broken = folder.appendingPathComponent("broken.mov")
        try Data(contentsOf: movie).prefix(Int(facts.bytes) / 2).write(to: broken)
        do {
            try await VideoShrinker.verify(AVURLAsset(url: broken), seconds: facts.seconds)
            XCTFail("It is broken")
        } catch {}
    }

    /// The finished copy is far worse than the tried part was. It gets a second chance with more room.
    func testATooBadCopyIsMadeAgain() async throws {
        let (asset, facts) = try await load(movie)
        let plan = try XCTUnwrap(ShrinkPlan(.smaller, base: 0.1, facts: facts, rate: 60_000, score: 0.9))
        let copy = folder.appendingPathComponent("again.mov")
        do {
            let used = try await VideoShrinker.make(asset, facts: facts, plan: plan, to: copy, type: .mov, date: nil) { _ in }
            XCTAssertGreaterThan(used.base, plan.base)
            let score = try await VideoTrial.score(AVURLAsset(url: copy), of: asset, facts: facts)
            XCTAssertGreaterThanOrEqual(score, try XCTUnwrap(plan.least))
        } catch VideoShrinker.Failure.worse {
            XCTAssertEqual(files, [], "Nothing is left behind")
        }
    }

    /// Nothing can reach what was promised here, so the copy is thrown away.
    func testABrokenPromiseLeavesNothing() async throws {
        let (asset, facts) = try await load(movie)
        var large = facts
        (large.width, large.height) = (3840, 2160)
        let plan = try XCTUnwrap(ShrinkPlan(.hd, base: 0.4, facts: large, rate: 400_000, score: 2))
        do {
            try await VideoShrinker.make(
                asset, facts: large, plan: plan, to: folder.appendingPathComponent("no.mov"), type: .mov, date: nil) { _ in }
            XCTFail("It can't be good enough")
        } catch VideoShrinker.Failure.worse {}
        XCTAssertEqual(files, [])
    }

    /// Stopped while it is tried or compared, again and again.
    func testStoppingATrial() async throws {
        let (asset, facts) = try await load(movie)
        for round in 1...6 {
            let folder = folder.appendingPathComponent("\(round)")
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            let task = Task { try await VideoTrial.run(asset, facts: facts, goals: Goal.allCases, in: folder) { _ in } }
            let score = Task { try await VideoTrial.score(asset, of: asset, facts: facts) }
            try await Task.sleep(nanoseconds: UInt64(round) * 60_000_000)
            task.cancel()
            score.cancel()
            _ = await (task.result, score.result)
        }
    }

    func testProResIsRecognised() async throws {
        let url = folder.appendingPathComponent("prores.mov")
        let writer = try AVAssetWriter(outputURL: url, fileType: .mov)
        let input = AVAssetWriterInput(mediaType: .video, outputSettings: [
            AVVideoCodecKey: AVVideoCodecType.proRes422, AVVideoWidthKey: 320, AVVideoHeightKey: 240,
        ])
        let adaptor = AVAssetWriterInputPixelBufferAdaptor(assetWriterInput: input, sourcePixelBufferAttributes: nil)
        writer.add(input)
        XCTAssertTrue(writer.startWriting())
        writer.startSession(atSourceTime: .zero)
        for frame in 0..<5 {
            var buffer: CVPixelBuffer?
            CVPixelBufferCreate(nil, 320, 240, kCVPixelFormatType_420YpCbCr8BiPlanarVideoRange, nil, &buffer)
            while !input.isReadyForMoreMediaData { try await Task.sleep(nanoseconds: 10_000_000) }
            XCTAssertTrue(adaptor.append(try XCTUnwrap(buffer), withPresentationTime: CMTime(value: CMTimeValue(frame), timescale: 10)))
        }
        input.markAsFinished()
        await writer.finishWriting()
        let (_, facts) = try await load(url)
        XCTAssertEqual(facts.losses, [.proRes])
        let (_, usual) = try await load(movie)
        XCTAssertEqual(usual.losses, [])
    }
}

/// Runs only when it is given real videos. The words the app uses rest on what comes out here.
final class CalibrationTests: XCTestCase {
    func testRealVideos() async throws {
        guard let path = ProcessInfo.processInfo.environment["CLIPS"] else { throw XCTSkip("No real videos here") }
        let folder = URL(fileURLWithPath: path)
        let clips = try FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil)
            .filter { $0.lastPathComponent.hasPrefix("clip-") }.sorted { $0.path < $1.path }
        XCTAssertTrue(VideoShrinker.canSpreadEvenly)
        for clip in clips {
            let name = clip.deletingPathExtension().lastPathComponent
            let asset = AVURLAsset(url: clip)
            let bytes = (try FileManager.default.attributesOfItem(atPath: clip.path)[.size] as? Int64) ?? 0
            let facts = try await VideoShrinker.facts(of: asset, bytes: bytes)
            func measure(_ plan: ShrinkPlan, _ kind: String) async throws {
                let copy = folder.appendingPathComponent("copy_\(name)_\(kind)_\(plan.base).mov")
                try await VideoShrinker.write(asset, facts: facts, plan: plan, to: copy, type: .mov, extras: .all) { _ in }
                let size = (try FileManager.default.attributesOfItem(atPath: copy.path)[.size] as? Int64) ?? 0
                let score = try await VideoTrial.score(AVURLAsset(url: copy), of: asset, facts: facts)
                print("WHOLE", name, kind, plan.base, String(format: "%.4f", score), Double(size) / Double(bytes))
            }
            for base in ShrinkPlan.rungs {
                if let plan = ShrinkPlan(.smaller, base: base, facts: facts) { try await measure(plan, "same") }
            }
            if let plan = ShrinkPlan(.hd, base: 3, facts: facts) { try await measure(plan, "hd") }
            let pieces = folder.appendingPathComponent("pieces-\(name)")
            try FileManager.default.createDirectory(at: pieces, withIntermediateDirectories: true)
            let start = Date()
            let trial = try await VideoTrial.run(asset, facts: facts, goals: Goal.allCases, in: pieces) { _ in }
            print("TRIAL", name, String(format: "%.1f s", Date().timeIntervalSince(start)), facts.width, facts.height, facts.seconds, bytes)
            for plan in trial.check.plans(for: facts) {
                let start = Date()
                let copy = folder.appendingPathComponent("made_\(name)_\(plan.goal.rawValue)_\(plan.base).mov")
                do {
                    let used = try await VideoShrinker.make(asset, facts: facts, plan: plan, to: copy, type: .mov, date: nil) { _ in }
                    let score = try await VideoTrial.score(AVURLAsset(url: copy), of: asset, facts: facts)
                    let size = (try FileManager.default.attributesOfItem(atPath: copy.path)[.size] as? Int64) ?? 0
                    print("MADE", name, plan.goal.rawValue, plan.base, used.base, String(format: "%.4f %.4f", plan.score ?? 0, score),
                          Double(plan.bytes) / Double(bytes), Double(size) / Double(bytes), String(format: "%.1f s", Date().timeIntervalSince(start)))
                } catch {
                    print("MADE", name, plan.goal.rawValue, plan.base, "failed", error)
                }
            }
        }
    }

    /// What other settings of the encoder would bring.
    func testOtherSettings() async throws {
        guard let path = ProcessInfo.processInfo.environment["SETTINGS"] else { throw XCTSkip("Only when asked for") }
        let folder = URL(fileURLWithPath: path)
        let clips = try FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil)
            .filter { $0.lastPathComponent.hasPrefix("clip-") }.sorted { $0.path < $1.path }
        for clip in clips {
            let name = clip.deletingPathExtension().lastPathComponent
            let asset = AVURLAsset(url: clip)
            let facts = try await VideoShrinker.facts(of: asset, bytes: 1)
            func measure(_ kind: String, _ base: Double, _ properties: [String: Any]) async throws {
                let copy = folder.appendingPathComponent("copy_\(name)_\(kind)_\(base).mov")
                try await encode(asset, facts, properties, to: copy)
                let score = try await VideoTrial.score(AVURLAsset(url: copy), of: asset, facts: facts)
                print("SETTING", name, kind, base, String(format: "%.4f", score))
            }
            for base in [1.4, 1.9, 2.2, 3, 4, 5.5] {
                let rate = ShrinkPlan(.smaller, base: base, facts: facts)!.bitrate
                try await measure("usual", base, [AVVideoAverageBitRateKey: rate])
                try await measure("even", base, [
                    AVVideoAverageBitRateKey: rate, kVTCompressionPropertyKey_SpatialAdaptiveQPLevel as String: kVTQPModulationLevel_Disable,
                ])
            }
            for quality in [0.3, 0.4, 0.5, 0.6, 0.7] {
                try await measure("quality", quality, [kVTCompressionPropertyKey_Quality as String: quality])
            }
        }
    }

    private func encode(_ asset: AVAsset, _ facts: VideoFacts, _ properties: [String: Any], to url: URL) async throws {
        let track = try await asset.loadTracks(withMediaType: .video)[0]
        let reader = try AVAssetReader(asset: asset)
        let output = AVAssetReaderTrackOutput(track: track, outputSettings: [
            kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_420YpCbCr8BiPlanarVideoRange,
        ])
        reader.add(output)
        let writer = try AVAssetWriter(outputURL: url, fileType: .mov)
        let input = AVAssetWriterInput(mediaType: .video, outputSettings: [
            AVVideoCodecKey: AVVideoCodecType.hevc, AVVideoWidthKey: facts.width, AVVideoHeightKey: facts.height,
            AVVideoCompressionPropertiesKey: properties.merging([
                AVVideoExpectedSourceFrameRateKey: Int(facts.framesPerSecond.rounded()),
                AVVideoProfileLevelKey: kVTProfileLevel_HEVC_Main_AutoLevel as String,
            ]) { first, _ in first },
        ])
        writer.add(input)
        XCTAssertTrue(reader.startReading())
        XCTAssertTrue(writer.startWriting(), "\(String(describing: writer.error))")
        writer.startSession(atSourceTime: .zero)
        while let sample = output.copyNextSampleBuffer() {
            while !input.isReadyForMoreMediaData { try await Task.sleep(nanoseconds: 1_000_000) }
            guard input.append(sample) else { break }
        }
        input.markAsFinished()
        await writer.finishWriting()
        XCTAssertEqual(writer.status, .completed, "\(String(describing: writer.error))")
    }
}
