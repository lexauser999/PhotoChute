import AVFoundation
import VideoToolbox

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

/// Encodes a video again in HEVC. The sound is copied as it is, and the date, place and camera
/// details move along. Frame rate, rotation and HDR colours stay the same.
enum VideoShrinker {
    enum Failure: Error { case noPicture, stereo, log, notSmaller, incomplete }

    static func facts(of asset: AVAsset, bytes: Int64) async throws -> VideoFacts {
        guard let picture = try await asset.loadTracks(withMediaType: .video).first else { throw Failure.noPicture }
        // Only one of the two eyes would survive.
        if try await picture.load(.mediaCharacteristics).contains(.containsStereoMultiviewVideo) { throw Failure.stereo }
        for format in try await picture.load(.formatDescriptions) {
            // Log video is for editing, and its colours can't be passed on here.
            let extensions = CMFormatDescriptionGetExtensions(format) as? [String: Any]
            if extensions?[kCMFormatDescriptionExtension_LogTransferFunction as String] != nil { throw Failure.log }
        }
        let (size, rate) = try await picture.load(.naturalSize, .nominalFrameRate)
        var other = 0.0
        for track in try await asset.loadTracks(withMediaType: .audio) {
            other += Double(try await track.load(.estimatedDataRate))
        }
        return VideoFacts(
            width: Int(abs(size.width)), height: Int(abs(size.height)), framesPerSecond: Double(rate),
            seconds: try await asset.load(.duration).seconds, bytes: bytes, otherRate: other)
    }

    /// Throws `CancellationError` if the task is cancelled. Never leaves a half-finished file behind.
    static func shrink(
        _ asset: AVAsset, facts: VideoFacts, plan: ShrinkPlan, to url: URL, type: AVFileType, date: Date?,
        progress: @escaping @Sendable (Double) -> Void
    ) async throws {
        do {
            do {
                try await write(asset, facts: facts, plan: plan, to: url, type: type, progress: progress)
            } catch {
                // Several sound tracks are linked to each other. If the file can't take the links, the sound matters more.
                let sounds = try await asset.loadTracks(withMediaType: .audio).count
                guard sounds > 1, !Task.isCancelled, !(error is Failure) else { throw error }
                try? FileManager.default.removeItem(at: url)
                try await write(asset, facts: facts, plan: plan, to: url, type: type, linksSound: false, progress: progress)
            }
            if let date { try MovieDates.set(date, in: url) }
            try await check(url, against: asset, facts: facts)
        } catch {
            try? FileManager.default.removeItem(at: url)
            throw error
        }
    }

    private static func write(
        _ asset: AVAsset, facts: VideoFacts, plan: ShrinkPlan, to url: URL, type: AVFileType, linksSound: Bool = true,
        progress: @escaping @Sendable (Double) -> Void
    ) async throws {
        guard let picture = try await asset.loadTracks(withMediaType: .video).first else { throw Failure.noPicture }
        let reader = try AVAssetReader(asset: asset)
        let writer = try AVAssetWriter(outputURL: url, fileType: type)
        writer.metadata = try await asset.load(.metadata)

        let (formats, turn, timescale, notes) = try await picture.load(
            .formatDescriptions, .preferredTransform, .naturalTimeScale, .metadata)
        // Turning a picture also moves it back into view, by as much as it is wide or high.
        var transform = turn
        transform.tx *= CGFloat(plan.width) / CGFloat(max(1, facts.width))
        transform.ty *= CGFloat(plan.height) / CGFloat(max(1, facts.height))
        let extensions = formats.first.flatMap { CMFormatDescriptionGetExtensions($0) as? [String: Any] } ?? [:]
        func value(_ key: CFString) -> String? { extensions[key as String] as? String }
        let curve = value(kCMFormatDescriptionExtension_TransferFunction)
        let isDeep = (extensions[kCMFormatDescriptionExtension_BitsPerComponent as String] as? Int ?? 8) > 8
            || curve == AVVideoTransferFunction_ITU_R_2100_HLG || curve == AVVideoTransferFunction_SMPTE_ST_2084_PQ

        let source = AVAssetReaderTrackOutput(track: picture, outputSettings: [
            kCVPixelBufferPixelFormatTypeKey as String: isDeep
                ? kCVPixelFormatType_420YpCbCr10BiPlanarVideoRange : kCVPixelFormatType_420YpCbCr8BiPlanarVideoRange,
        ])
        source.alwaysCopiesSampleData = false
        var compression: [String: Any] = [
            AVVideoAverageBitRateKey: plan.bitrate,
            AVVideoExpectedSourceFrameRateKey: Int(max(1, facts.framesPerSecond.rounded())),
            AVVideoProfileLevelKey: isDeep
                ? kVTProfileLevel_HEVC_Main10_AutoLevel as String : kVTProfileLevel_HEVC_Main_AutoLevel as String,
        ]
        var settings: [String: Any] = [
            AVVideoCodecKey: AVVideoCodecType.hevc,
            AVVideoWidthKey: plan.width,
            AVVideoHeightKey: plan.height,
            AVVideoScalingModeKey: AVVideoScalingModeResize,
            AVVideoCompressionPropertiesKey: compression,
        ]
        // Without these, HDR colours would look washed out.
        if let primaries = value(kCMFormatDescriptionExtension_ColorPrimaries), let curve,
           let matrix = value(kCMFormatDescriptionExtension_YCbCrMatrix) {
            settings[AVVideoColorPropertiesKey] = [
                AVVideoColorPrimariesKey: primaries, AVVideoTransferFunctionKey: curve, AVVideoYCbCrMatrixKey: matrix,
            ]
        }
        if isDeep {
            // Asks for the brightness details that Dolby Vision keeps for every frame, where the encoder can.
            compression[kVTCompressionPropertyKey_HDRMetadataInsertionMode as String] = kVTHDRMetadataInsertionMode_Auto as String
            var richer = settings
            richer[AVVideoCompressionPropertiesKey] = compression
            if writer.canApply(outputSettings: richer, forMediaType: .video) { settings = richer }
        }
        guard writer.canApply(outputSettings: settings, forMediaType: .video) else { throw Failure.incomplete }
        let input = AVAssetWriterInput(mediaType: .video, outputSettings: settings)
        // Lens details are kept with the picture, not with the file.
        input.metadata = notes
        input.transform = transform
        input.mediaTimeScale = timescale
        var pairs = [(input, source)]

        var sounds: [(track: AVAssetTrack, input: AVAssetWriterInput)] = []
        for track in try await asset.loadTracks(withMediaType: .audio) {
            let (formats, isEnabled, language) = try await track.load(.formatDescriptions, .isEnabled, .languageCode)
            let input = AVAssetWriterInput(mediaType: .audio, outputSettings: nil, sourceFormatHint: formats.first)
            input.marksOutputTrackAsEnabled = isEnabled
            input.languageCode = language
            pairs.append((input, AVAssetReaderTrackOutput(track: track, outputSettings: nil)))
            sounds.append((track, input))
        }
        for (input, output) in pairs {
            input.expectsMediaDataInRealTime = false
            guard writer.canAdd(input), reader.canAdd(output) else { throw Failure.incomplete }
            writer.add(input)
            reader.add(output)
        }

        if linksSound, sounds.count > 1 { try await link(sounds, of: asset, in: writer) }

        guard writer.startWriting() else { throw writer.error ?? Failure.incomplete }
        guard reader.startReading() else {
            writer.cancelWriting()
            throw reader.error ?? Failure.incomplete
        }
        writer.startSession(atSourceTime: .zero)
        let stop = Flag()
        await withTaskCancellationHandler {
            await copy(pairs, writer: writer, seconds: facts.seconds, stop: stop, progress: progress)
        } onCancel: { stop.set() }
        if Task.isCancelled || reader.status != .completed || writer.status != .writing {
            let error = Task.isCancelled ? CancellationError() : writer.error ?? reader.error ?? Failure.incomplete
            // Nothing reads any more by now, so this can't pull the rug from under a stream.
            reader.cancelReading()
            writer.cancelWriting()
            throw error
        }
        await writer.finishWriting()
        guard writer.status == .completed else { throw writer.error ?? Failure.incomplete }
    }

    /// Spatial sound comes with a plain stereo track, and players have to know that only one of them is to be heard
    /// and which one replaces the other.
    private static func link(
        _ sounds: [(track: AVAssetTrack, input: AVAssetWriterInput)], of asset: AVAsset, in writer: AVAssetWriter
    ) async throws {
        func input(_ id: CMPersistentTrackID) -> AVAssetWriterInput? { sounds.first { $0.track.trackID == id }?.input }
        for group in try await asset.load(.trackGroups) {
            let members = sounds.filter { group.trackIDs.contains(NSNumber(value: $0.track.trackID)) }
            guard members.count > 1 else { continue }
            var first = members[0].input
            for member in members where try await member.track.load(.isEnabled) {
                first = member.input
                break
            }
            let new = AVAssetWriterInputGroup(inputs: members.map(\.input), defaultInput: first)
            if writer.canAdd(new) { writer.add(new) }
        }
        let kind = AVAssetTrack.AssociationType.audioFallback
        for sound in sounds {
            for other in try await sound.track.loadAssociatedTracks(ofType: kind) {
                if let fallback = input(other.trackID),
                   sound.input.canAddTrackAssociation(withTrackOf: fallback, type: kind.rawValue) {
                    sound.input.addTrackAssociation(withTrackOf: fallback, type: kind.rawValue)
                }
            }
        }
    }

    /// Picture and sound each at their own pace, since the writer decides which one it needs next.
    private static func copy(
        _ pairs: [(AVAssetWriterInput, AVAssetReaderTrackOutput)], writer: AVAssetWriter, seconds: Double,
        stop: Flag, progress: @escaping @Sendable (Double) -> Void
    ) async {
        let queues = pairs.indices.map { DispatchQueue(label: "shrink-\($0)", qos: .utility) }
        let watch = DispatchSource.makeTimerSource(queue: DispatchQueue(label: "shrink-watch", qos: .utility))
        await withCheckedContinuation { (done: CheckedContinuation<Void, Never>) in
            let open = OpenStreams(pairs.count) { done.resume() }
            // After a failure, or when it was stopped, the writer may never ask for anything again.
            // Each stream is then closed on its own queue, so never in the middle of reading.
            watch.setEventHandler {
                guard stop.isSet || writer.status != .writing else { return }
                stop.set()
                for (index, queue) in queues.enumerated() { queue.async { open.close(index) } }
            }
            watch.schedule(deadline: .now() + 0.2, repeating: 0.2)
            watch.resume()
            for (index, (input, output)) in pairs.enumerated() {
                var shown = 0.0
                input.requestMediaDataWhenReady(on: queues[index]) {
                    while !stop.isSet, open.contains(index), input.isReadyForMoreMediaData {
                        let hasMore: Bool = autoreleasepool {
                            guard writer.status == .writing, let sample = output.copyNextSampleBuffer() else { return false }
                            if index == 0, seconds > 0 {
                                let share = min(1, CMSampleBufferGetPresentationTimeStamp(sample).seconds / seconds)
                                if share - shown > 0.01 {
                                    shown = share
                                    progress(share)
                                }
                            }
                            return input.append(sample)
                        }
                        guard !hasMore else { continue }
                        if writer.status == .writing { input.markAsFinished() }
                        open.close(index)
                    }
                }
            }
        }
        watch.cancel()
    }

    /// Set once, from any thread.
    private final class Flag: @unchecked Sendable {
        private let lock = NSLock()
        private var value = false
        var isSet: Bool { lock.withLock { value } }
        func set() { lock.withLock { value = true } }
    }

    /// Calls back once, when nothing is left to copy.
    private final class OpenStreams: @unchecked Sendable {
        private let lock = NSLock()
        private var open: Set<Int>
        private var whenDone: (() -> Void)?

        init(_ count: Int, whenDone: @escaping () -> Void) {
            open = Set(0..<count)
            self.whenDone = whenDone
        }

        func contains(_ index: Int) -> Bool { lock.withLock { open.contains(index) } }

        func close(_ index: Int) {
            let done: (() -> Void)? = lock.withLock {
                open.remove(index)
                guard open.isEmpty else { return nil }
                defer { whenDone = nil }
                return whenDone
            }
            done?()
        }
    }

    /// The original may be deleted afterwards, so the result is read back first.
    private static func check(_ url: URL, against original: AVAsset, facts: VideoFacts) async throws {
        let result = AVURLAsset(url: url)
        let seconds = try await result.load(.duration).seconds
        let pictures = try await result.loadTracks(withMediaType: .video)
        let sounds = try await result.loadTracks(withMediaType: .audio).count
        let wanted = try await original.loadTracks(withMediaType: .audio).count
        guard let picture = pictures.first, pictures.count == 1, sounds == wanted, abs(seconds - facts.seconds) < 0.5 else {
            throw Failure.incomplete
        }
        // Complete sound could hide that the picture ends early.
        if let old = try await original.loadTracks(withMediaType: .video).first {
            let length = (try await old.load(.timeRange).duration.seconds, try await picture.load(.timeRange).duration.seconds)
            guard length.0 - length.1 < 0.5 else { throw Failure.incomplete }
        }
        let bytes = try FileManager.default.attributesOfItem(atPath: url.path)[.size] as? Int64 ?? .max
        guard Double(bytes) < 0.95 * Double(facts.bytes) else { throw Failure.notSmaller }
    }
}

/// The dates inside a movie file. iOS writes the current time there, so the original date is put back.
enum MovieDates {
    /// Movie files count from 1904.
    private static let offset: TimeInterval = 2_082_844_800

    static func set(_ date: Date, in url: URL) throws {
        let file = try FileHandle(forUpdating: url)
        defer { try? file.close() }
        guard let (start, moov) = try header(of: file) else { throw CocoaError(.fileReadCorruptFile) }
        var bytes = moov
        patch(&bytes, 0..<bytes.count, UInt64(max(0, date.timeIntervalSince1970 + offset)))
        try file.seek(toOffset: start)
        try file.write(contentsOf: Data(bytes))
    }

    static func date(in url: URL) throws -> Date? {
        let file = try FileHandle(forReadingFrom: url)
        defer { try? file.close() }
        guard let (_, moov) = try header(of: file) else { return nil }
        for box in boxes(in: moov, 0..<moov.count) where box.name == "mvhd" {
            let isLong = moov[box.body.lowerBound] == 1
            let seconds = number(moov, box.body.lowerBound + 4, isLong ? 8 : 4)
            return Date(timeIntervalSince1970: Double(seconds) - offset)
        }
        return nil
    }

    /// The contents of the `moov` box and where they start.
    private static func header(of file: FileHandle) throws -> (UInt64, [UInt8])? {
        let end = try file.seekToEnd()
        var place: UInt64 = 0
        while place + 8 <= end {
            try file.seek(toOffset: place)
            let head = [UInt8](try file.read(upToCount: 16) ?? Data())
            guard head.count >= 8 else { return nil }
            var size = number(head, 0, 4)
            var headSize: UInt64 = 8
            if size == 1, head.count == 16 {
                size = number(head, 8, 8)
                headSize = 16
            } else if size == 0 {
                size = end - place
            }
            guard size >= headSize, size <= end - place else { return nil }
            if String(decoding: head[4..<8], as: UTF8.self) == "moov" {
                try file.seek(toOffset: place + headSize)
                return (place + headSize, [UInt8](try file.read(upToCount: Int(size - headSize)) ?? Data()))
            }
            place += size
        }
        return nil
    }

    private static func number(_ bytes: [UInt8], _ place: Int, _ count: Int) -> UInt64 {
        guard place + count <= bytes.count else { return 0 }
        return bytes[place..<place + count].reduce(0) { $0 << 8 | UInt64($1) }
    }

    private static func boxes(in bytes: [UInt8], _ range: Range<Int>) -> [(name: String, body: Range<Int>)] {
        var found: [(String, Range<Int>)] = []
        var place = range.lowerBound
        while place + 8 <= range.upperBound {
            let size = Int(number(bytes, place, 4))
            guard size >= 8, place + size <= range.upperBound else { break }
            found.append((String(decoding: bytes[place + 4..<place + 8], as: UTF8.self), place + 8..<place + size))
            place += size
        }
        return found
    }

    private static func patch(_ bytes: inout [UInt8], _ range: Range<Int>, _ seconds: UInt64) {
        for box in boxes(in: bytes, range) {
            switch box.name {
            case "trak", "mdia":
                patch(&bytes, box.body, seconds)
            case "mvhd", "tkhd", "mdhd":
                // Created and modified follow each other, in four or eight bytes each.
                let width = bytes[box.body.lowerBound] == 1 ? 8 : 4
                guard box.body.count >= 4 + 2 * width else { continue }
                for index in 0..<2 * width {
                    let shift = 8 * (width - 1 - index % width)
                    bytes[box.body.lowerBound + 4 + index] = UInt8(truncatingIfNeeded: seconds >> UInt64(shift))
                }
            default: break
            }
        }
    }
}
