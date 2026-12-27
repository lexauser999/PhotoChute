import AVFoundation
import XCTest
@testable import ReviewCore

final class VideoShrinkerTests: XCTestCase {
    private var folder: URL!
    private let here = URL(fileURLWithPath: #filePath).deletingLastPathComponent()

    override func setUpWithError() throws {
        folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    }

    override func tearDown() { try? FileManager.default.removeItem(at: folder) }

    private func shrink(
        _ source: URL, _ type: AVFileType, date: Date
    ) async throws -> (before: AVURLAsset, after: AVURLAsset, plan: ShrinkPlan) {
        let before = AVURLAsset(url: source)
        let facts = try await VideoShrinker.facts(of: before, bytes: size(source))
        let plan = try XCTUnwrap(ShrinkPlan(.smaller, base: 2.2, facts: facts))
        let target = folder.appendingPathComponent("out").appendingPathExtension(source.pathExtension)
        try await VideoShrinker.shrink(before, facts: facts, plan: plan, to: target, type: type, date: date) { _ in }
        print("\(source.lastPathComponent): \(size(source)) -> \(size(target)), estimated \(plan.bytes)")
        XCTAssertLessThan(Double(size(target)), 0.8 * Double(size(source)))
        XCTAssertEqual(try MovieDates.date(in: target), date)
        return (before, AVURLAsset(url: target), plan)
    }

    private func size(_ url: URL) -> Int64 {
        (try? FileManager.default.attributesOfItem(atPath: url.path)[.size] as? Int64) ?? 0
    }

    private func picture(_ asset: AVAsset) async throws -> AVAssetTrack {
        let tracks = try await asset.loadTracks(withMediaType: .video)
        return try XCTUnwrap(tracks.first)
    }

    private func texts(_ asset: AVAsset) async throws -> [String: String] {
        var found: [String: String] = [:]
        for item in try await asset.load(.metadata) {
            if let name = item.identifier?.rawValue, let text = try await item.load(.stringValue) { found[name] = text }
        }
        return found
    }

    /// Like an iPhone recording: date with time zone, place, maker and model.
    func testDetailsSurvive() async throws {
        let source = here.deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent("UITests/Media/video-big.MOV")
        let date = Date(timeIntervalSince1970: 1_750_407_330)
        XCTAssertEqual(try MovieDates.date(in: source), date)
        let (before, after, _) = try await shrink(source, .mov, date: date)
        let (old, new) = (try await texts(before), try await texts(after))
        print("details", old, new)
        for name in ["creationdate", "location.ISO6709", "make", "model"] {
            let key = "mdta/com.apple.quicktime." + name
            XCTAssertNotNil(old[key], name)
            XCTAssertEqual(new[key], old[key], name)
        }
        let sound = try await after.loadTracks(withMediaType: .audio)
        XCTAssertEqual(sound.count, 1)
        let rates = (try await picture(before).load(.nominalFrameRate), try await picture(after).load(.nominalFrameRate))
        XCTAssertEqual(rates.0, rates.1, accuracy: 0.1)
    }

    func testRotationHDRAndPlaceInMP4() async throws {
        let date = Date(timeIntervalSince1970: 1_709_373_600)
        let (before, after, plan) = try await shrink(here.appendingPathComponent("Media/hdr-turned.mp4"), .mp4, date: date)
        let (old, new) = (try await picture(before), try await picture(after))
        let turns = (try await old.load(.preferredTransform), try await new.load(.preferredTransform))
        XCTAssertEqual(turns.0.b, turns.1.b)
        XCTAssertNotEqual(turns.1.b, 0, "The test clip is turned")
        // Turning moves the picture as well. That has to shrink along with it.
        let full = try await old.load(.naturalSize)
        let was = CGRect(origin: .zero, size: full).applying(turns.0)
        let isNow = CGRect(x: 0, y: 0, width: plan.width, height: plan.height).applying(turns.1)
        XCTAssertEqual(isNow.minX / isNow.width, was.minX / was.width, accuracy: 0.01)
        XCTAssertEqual(isNow.minY / isNow.height, was.minY / was.height, accuracy: 0.01)
        let stored = try await new.load(.naturalSize)
        XCTAssertEqual(stored, CGSize(width: plan.width, height: plan.height))
        let format = try await new.load(.formatDescriptions).first
        let extensions = format.flatMap { CMFormatDescriptionGetExtensions($0) as? [String: Any] }
        XCTAssertEqual(
            extensions?[kCMFormatDescriptionExtension_TransferFunction as String] as? String,
            AVVideoTransferFunction_ITU_R_2100_HLG)
        let places = (try await texts(before), try await texts(after))
        print("places", places)
        XCTAssertTrue(places.1.values.contains { $0.hasPrefix("+48.8584") }, "The place is still in the file")
    }

    /// Two notes for one second each, and which track they are about.
    private func addNotes(_ name: String, about track: AVAssetWriterInput, to writer: AVAssetWriter) throws -> () -> Void {
        let groups = try (0..<2).map { second -> AVTimedMetadataGroup in
            let item = AVMutableMetadataItem()
            item.identifier = AVMetadataItem.identifier(forKey: name, keySpace: .quickTimeMetadata)
            item.dataType = kCMMetadataBaseDataType_UTF8 as String
            item.value = "note \(second)" as NSString
            return AVTimedMetadataGroup(items: [item], timeRange: CMTimeRange(
                start: CMTime(value: CMTimeValue(second), timescale: 1), duration: CMTime(value: 1, timescale: 1)))
        }
        let format = try XCTUnwrap(groups[0].copyFormatDescription())
        let input = AVAssetWriterInput(mediaType: .metadata, outputSettings: nil, sourceFormatHint: format)
        let adaptor = AVAssetWriterInputMetadataAdaptor(assetWriterInput: input)
        writer.add(input)
        input.addTrackAssociation(withTrackOf: track, type: AVAssetTrack.AssociationType.metadataReferent.rawValue)
        return {
            for group in groups { XCTAssertTrue(adaptor.append(group)) }
            input.markAsFinished()
        }
    }

    private func notes(_ movie: AVAsset) async throws -> [String] {
        var found: [String] = []
        for track in try await movie.loadTracks(withMediaType: .metadata) {
            let reader = try AVAssetReader(asset: movie)
            let output = AVAssetReaderTrackOutput(track: track, outputSettings: nil)
            let adaptor = AVAssetReaderOutputMetadataAdaptor(assetReaderTrackOutput: output)
            reader.add(output)
            XCTAssertTrue(reader.startReading())
            while let group = adaptor.nextTimedMetadataGroup() {
                for item in group.items { if let text = try await item.load(.stringValue) { found.append(text) } }
            }
            let about = try await track.loadAssociatedTracks(ofType: .metadataReferent)
            XCTAssertEqual(about.map(\.mediaType), [.video])
        }
        return found
    }

    /// Spatial sound comes as two tracks that belong together, of which only one is on. The notes about it
    /// run along in a track of their own, without which Photos offers no Audio Mix.
    func testTwoSoundTracksStayLinked() async throws {
        let source = AVURLAsset(url: here.deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent("UITests/Media/video-big.MOV"))
        let two = folder.appendingPathComponent("two.mov")
        let reader = try AVAssetReader(asset: source)
        let writer = try AVAssetWriter(outputURL: two, fileType: .mov)
        let video = try await picture(source)
        let sounds = try await source.loadTracks(withMediaType: .audio)
        let sound = try XCTUnwrap(sounds.first)
        var pairs: [(AVAssetWriterInput, AVAssetReaderTrackOutput)] = []
        for track in [video, sound, sound] {
            let hint = try await track.load(.formatDescriptions).first
            let input = AVAssetWriterInput(mediaType: track.mediaType, outputSettings: nil, sourceFormatHint: hint)
            let output = AVAssetReaderTrackOutput(track: track, outputSettings: nil)
            writer.add(input)
            reader.add(output)
            pairs.append((input, output))
        }
        let kind = AVAssetTrack.AssociationType.audioFallback.rawValue
        writer.add(AVAssetWriterInputGroup(inputs: [pairs[1].0, pairs[2].0], defaultInput: pairs[1].0))
        XCTAssertTrue(pairs[2].0.canAddTrackAssociation(withTrackOf: pairs[1].0, type: kind))
        pairs[2].0.addTrackAssociation(withTrackOf: pairs[1].0, type: kind)
        let writeNotes = [
            try addNotes("com.apple.quicktime.sound-note", about: pairs[0].0, to: writer),
            try addNotes("com.apple.quicktime.cinematic-note", about: pairs[0].0, to: writer),
        ]
        XCTAssertTrue(writer.startWriting() && reader.startReading())
        writer.startSession(atSourceTime: .zero)
        writeNotes.forEach { $0() }
        await withTaskGroup(of: Void.self) { group in
            for (index, pair) in pairs.enumerated() {
                nonisolated(unsafe) let (input, output) = pair
                group.addTask {
                    await withCheckedContinuation { (done: CheckedContinuation<Void, Never>) in
                        input.requestMediaDataWhenReady(on: DispatchQueue(label: "copy-\(index)")) {
                            while input.isReadyForMoreMediaData {
                                guard let sample = output.copyNextSampleBuffer() else {
                                    input.markAsFinished()
                                    return done.resume()
                                }
                                input.append(sample)
                            }
                        }
                    }
                }
            }
        }
        await writer.finishWriting()
        XCTAssertEqual(writer.status, .completed)

        let (before, after, _) = try await shrink(two, .mov, date: Date(timeIntervalSince1970: 1_750_407_330))
        for movie in [before, after] {
            let tracks = try await movie.loadTracks(withMediaType: .audio)
            XCTAssertEqual(tracks.count, 2)
            var isOn: [Bool] = []
            var links = 0
            for track in tracks {
                isOn.append(try await track.load(.isEnabled))
                links += try await track.loadAssociatedTracks(ofType: .audioFallback).count
            }
            let groups = try await movie.load(.trackGroups)
            print("sound", isOn, links, groups.map(\.trackIDs))
            XCTAssertEqual(isOn.filter { $0 }.count, 1)
            XCTAssertEqual(links, 1)
            XCTAssertTrue(groups.contains { $0.trackIDs.count == 2 })
        }
        let texts = (try await notes(before), try await notes(after))
        XCTAssertEqual(texts.0.count, 4)
        XCTAssertEqual(texts.1, ["note 0", "note 1"], "Without the ones that only made sense with separate depth")
    }

    func testStoppingLeavesNothing() async throws {
        let source = AVURLAsset(url: here.appendingPathComponent("Media/hdr-turned.mp4"))
        let facts = try await VideoShrinker.facts(of: source, bytes: size(source.url))
        let plan = try XCTUnwrap(ShrinkPlan(.best, base: 5.5, facts: facts))
        let target = folder.appendingPathComponent("stopped.mp4")
        let task = Task {
            withUnsafeCurrentTask { $0?.cancel() }
            try await VideoShrinker.shrink(source, facts: facts, plan: plan, to: target, type: .mp4, date: nil) { _ in }
        }
        do {
            try await task.value
            XCTFail("It should have stopped")
        } catch {}
        XCTAssertFalse(FileManager.default.fileExists(atPath: target.path))
    }

    /// Stopped while frames are being read and written, again and again. It must neither hang nor crash.
    func testStoppingInTheMiddle() async throws {
        let source = AVURLAsset(url: here.deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent("UITests/Media/video-big.MOV"))
        let facts = try await VideoShrinker.facts(of: source, bytes: size(source.url))
        let plan = try XCTUnwrap(ShrinkPlan(.best, base: 5.5, facts: facts))
        for round in 1...8 {
            let target = folder.appendingPathComponent("stopped-\(round).mov")
            let task = Task {
                try await VideoShrinker.shrink(source, facts: facts, plan: plan, to: target, type: .mov, date: nil) { _ in }
            }
            try await Task.sleep(nanoseconds: UInt64(round) * 25_000_000)
            task.cancel()
            // On a fast machine it may just have finished.
            if case .failure = await task.result {
                XCTAssertFalse(FileManager.default.fileExists(atPath: target.path))
            }
        }
    }
}
