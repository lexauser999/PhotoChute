import AVFoundation
import VideoToolbox

/// Encodes a video again in HEVC. The sound is copied as it is, and the date, place and camera
/// details move along. Frame rate, rotation and HDR colours stay the same.
enum VideoShrinker {
    enum Failure: Error {
        case noPicture, stereo, log, depth, incomplete
        /// Hardly anything would be saved.
        case notSmaller
        /// Even the gentlest way could be seen.
        case visible
        /// The finished copy matches the original less than the tried part did.
        case worse(promised: Double, found: Double)
    }

    #if os(macOS)
    /// For tests, because the encoders of Apple's devices don't all work alike.
    nonisolated(unsafe) static var isInSoftware = false
    #endif

    static func facts(of asset: AVAsset, bytes: Int64) async throws -> VideoFacts {
        let pictures = try await asset.loadTracks(withMediaType: .video)
        guard let picture = pictures.first else { throw Failure.noPicture }
        // Cinematic videos exist twice: as filmed, with a second picture that holds the depth, and finished, with the
        // blur in it. From the first one, the blur would be missing.
        let depth = try await asset.loadTracks(withMediaType: AVMediaType(rawValue: "auxv"))
        guard pictures.count == 1, depth.isEmpty else { throw Failure.depth }
        // Only one of the two eyes would survive.
        if try await picture.load(.mediaCharacteristics).contains(.containsStereoMultiviewVideo) { throw Failure.stereo }
        for format in try await picture.load(.formatDescriptions) {
            // Log video is for editing, and its colours can't be passed on here.
            let extensions = CMFormatDescriptionGetExtensions(format) as? [String: Any]
            if extensions?[kCMFormatDescriptionExtension_LogTransferFunction as String] != nil { throw Failure.log }
        }
        let (size, rate) = try await picture.load(.naturalSize, .nominalFrameRate)
        var losses: Set<VideoFacts.Loss> = []
        if try await picture.load(.formatDescriptions).contains(where: isProRes) { losses.insert(.proRes) }
        for type in [AVMediaType.text, .subtitle, .closedCaption] where try await !asset.loadTracks(withMediaType: type).isEmpty {
            losses.insert(.texts)
        }
        if try await !asset.load(.availableChapterLocales).isEmpty { losses.insert(.texts) }
        var other = 0.0
        for track in try await asset.loadTracks(withMediaType: .audio) {
            other += Double(try await track.load(.estimatedDataRate))
        }
        return VideoFacts(
            width: Int(abs(size.width)), height: Int(abs(size.height)), framesPerSecond: Double(rate),
            seconds: try await asset.load(.duration).seconds, bytes: bytes, otherRate: other, losses: losses)
    }

    /// All kinds of it have a name that starts with "ap".
    private static func isProRes(_ format: CMFormatDescription) -> Bool {
        let type = CMFormatDescriptionGetMediaSubType(format)
        return type >> 16 == 0x6170
    }

    /// Keeps bright colours, which need more than eight bits.
    static func isDeep(_ format: CMFormatDescription?) -> Bool {
        let extensions = format.flatMap { CMFormatDescriptionGetExtensions($0) as? [String: Any] } ?? [:]
        let curve = extensions[kCMFormatDescriptionExtension_TransferFunction as String] as? String
        return (extensions[kCMFormatDescriptionExtension_BitsPerComponent as String] as? Int ?? 8) > 8
            || curve == AVVideoTransferFunction_ITU_R_2100_HLG || curve == AVVideoTransferFunction_SMPTE_ST_2084_PQ
    }

    static func format(isDeep: Bool) -> OSType {
        isDeep ? kCVPixelFormatType_420YpCbCr10BiPlanarVideoRange : kCVPixelFormatType_420YpCbCr8BiPlanarVideoRange
    }

    enum Step { case working(Double), comparing }

    /// Makes the whole copy and looks at it next to the original. If it turned out worse than the tried part, it is made
    /// once more with a little more room. Returns what it was made with. Leaves no file behind if it throws.
    @discardableResult
    static func make(
        _ asset: AVAsset, facts: VideoFacts, plan: ShrinkPlan, to url: URL, type: AVFileType, date: Date?,
        report: @escaping @Sendable (Step) -> Void
    ) async throws -> ShrinkPlan {
        var plan = plan
        var isSecond = false
        while true {
            try await shrink(asset, facts: facts, plan: plan, to: url, type: type, date: date) { report(.working($0)) }
            do {
                report(.comparing)
                let score = try await VideoTrial.score(AVURLAsset(url: url), of: asset, facts: facts)
                if score >= plan.least ?? 0 { return plan }
                guard !isSecond, let better = plan.better(for: facts) else { throw Failure.worse(promised: plan.least ?? 0, found: score) }
                plan = better
                isSecond = true
                try? FileManager.default.removeItem(at: url)
            } catch {
                try? FileManager.default.removeItem(at: url)
                throw error
            }
        }
    }

    /// For a file that was copied and not made again: whether it is all there and can be played.
    static func verify(_ movie: AVAsset, seconds: Double) async throws {
        let length = try await movie.load(.duration).seconds
        guard abs(length - seconds) < 0.5 else { throw Failure.incomplete }
        let facts = VideoFacts(width: 480, height: 270, framesPerSecond: 30, seconds: length, bytes: 0)
        // Comparing it with itself means reading pictures from all over it.
        guard try await VideoTrial.score(movie, of: movie, facts: facts) > 0 else { throw Failure.incomplete }
    }

    /// Throws `CancellationError` if the task is cancelled. Never leaves a half-finished file behind.
    static func shrink(
        _ asset: AVAsset, facts: VideoFacts, plan: ShrinkPlan, to url: URL, type: AVFileType, date: Date?,
        progress: @escaping @Sendable (Double) -> Void
    ) async throws {
        do {
            // If the file can't take everything, picture and sound matter most.
            var extras = Extras.all
            while true {
                do {
                    try await write(asset, facts: facts, plan: plan, to: url, type: type, extras: extras, progress: progress)
                    break
                } catch {
                    guard !Task.isCancelled, !(error is Failure), let less = try await fewer(extras, for: asset) else { throw error }
                    extras = less
                    try? FileManager.default.removeItem(at: url)
                }
            }
            if let date { try MovieDates.set(date, in: url) }
            try await check(url, against: asset, facts: facts)
        } catch {
            try? FileManager.default.removeItem(at: url)
            throw error
        }
    }

    enum Extras { case all, onlyLinks, none }

    /// Nil if leaving something out makes no difference.
    private static func fewer(_ extras: Extras, for asset: AVAsset) async throws -> Extras? {
        if extras == .none { return nil }
        let notes = try await asset.loadTracks(withMediaType: .metadata)
        if extras == .all, !notes.isEmpty { return .onlyLinks }
        let sounds = try await asset.loadTracks(withMediaType: .audio)
        return sounds.count > 1 ? Extras.none : nil
    }

    /// The finished version of a cinematic video is an ordinary one, and must not claim to be anything else.
    private static func isCinematic(_ name: String?) -> Bool { name?.contains("cinematic") == true }

    /// Whether the encoder can keep to a quality instead of a number of bits. Hard scenes then get more room by themselves,
    /// and on real videos most copies got smaller that way.
    static let canKeepQuality: Bool = {
        var found: CFDictionary?
        let result = VTCopySupportedPropertyDictionaryForEncoder(
            width: 1920, height: 1080, codecType: kCMVideoCodecType_HEVC, encoderSpecification: nil,
            encoderIDOut: nil, supportedPropertiesOut: &found)
        return result == noErr && (found as? [String: Any])?[kVTCompressionPropertyKey_Quality as String] != nil
    }()

    static func write(
        _ asset: AVAsset, facts: VideoFacts, plan: ShrinkPlan, to url: URL, type: AVFileType, extras: Extras,
        progress: @escaping @Sendable (Double) -> Void
    ) async throws {
        guard let picture = try await asset.loadTracks(withMediaType: .video).first else { throw Failure.noPicture }
        let reader = try AVAssetReader(asset: asset)
        let writer = try AVAssetWriter(outputURL: url, fileType: type)
        writer.metadata = try await asset.load(.metadata).filter { !isCinematic($0.identifier?.rawValue) }

        let (formats, turn, timescale, notes) = try await picture.load(
            .formatDescriptions, .preferredTransform, .naturalTimeScale, .metadata)
        // Turning a picture also moves it back into view, by as much as it is wide or high.
        var transform = turn
        transform.tx *= CGFloat(plan.width) / CGFloat(max(1, facts.width))
        transform.ty *= CGFloat(plan.height) / CGFloat(max(1, facts.height))
        let extensions = formats.first.flatMap { CMFormatDescriptionGetExtensions($0) as? [String: Any] } ?? [:]
        func value(_ key: CFString) -> String? { extensions[key as String] as? String }
        let curve = value(kCMFormatDescriptionExtension_TransferFunction)
        let isDeep = isDeep(formats.first)

        let source = AVAssetReaderTrackOutput(track: picture, outputSettings: [
            kCVPixelBufferPixelFormatTypeKey as String: format(isDeep: isDeep),
        ])
        source.alwaysCopiesSampleData = false
        var compression: [String: Any] = [
            AVVideoExpectedSourceFrameRateKey: Int(max(1, facts.framesPerSecond.rounded())),
            AVVideoProfileLevelKey: isDeep
                ? kVTProfileLevel_HEVC_Main10_AutoLevel as String : kVTProfileLevel_HEVC_Main_AutoLevel as String,
        ]
        if let quality = plan.quality {
            compression[kVTCompressionPropertyKey_Quality as String] = quality
        } else {
            compression[AVVideoAverageBitRateKey] = plan.bitrate
        }
        var settings: [String: Any] = [
            AVVideoCodecKey: AVVideoCodecType.hevc,
            AVVideoWidthKey: plan.width,
            AVVideoHeightKey: plan.height,
            AVVideoScalingModeKey: AVVideoScalingModeResize,
            AVVideoCompressionPropertiesKey: compression,
        ]
        #if os(macOS)
        if isInSoftware {
            settings[AVVideoEncoderSpecificationKey] = [
                kVTVideoEncoderSpecification_EnableHardwareAcceleratedVideoEncoder as String: false,
            ]
        }
        #endif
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
        var copied = [(track: picture, input: input)] + sounds
        // Notes that run along with the picture. Audio Mix in Photos needs the one about spatial sound.
        let along = try await asset.loadTracks(withMediaType: .metadata)
        for track in extras == .all ? along : [] {
            guard let format = try await track.load(.formatDescriptions).first else { continue }
            let names = CMMetadataFormatDescriptionGetIdentifiers(format) as? [String] ?? []
            let input = AVAssetWriterInput(mediaType: .metadata, outputSettings: nil, sourceFormatHint: format)
            let output = AVAssetReaderTrackOutput(track: track, outputSettings: nil)
            // Some kinds of file have no room for them.
            guard !names.contains(where: isCinematic), writer.canAdd(input), reader.canAdd(output) else { continue }
            pairs.append((input, output))
            copied.append((track, input))
        }
        for (input, output) in pairs {
            input.expectsMediaDataInRealTime = false
            guard writer.canAdd(input), reader.canAdd(output) else { throw Failure.incomplete }
            writer.add(input)
            reader.add(output)
        }

        if extras != .none { try await link(copied, sounds: sounds, of: asset, in: writer) }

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
    /// and which one replaces the other. Notes say which track they are about.
    private static func link(
        _ copied: [(track: AVAssetTrack, input: AVAssetWriterInput)], sounds: [(track: AVAssetTrack, input: AVAssetWriterInput)],
        of asset: AVAsset, in writer: AVAssetWriter
    ) async throws {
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
        for (track, input) in copied {
            for kind in try await track.load(.availableTrackAssociationTypes) {
                for other in try await track.loadAssociatedTracks(ofType: kind) {
                    if let target = copied.first(where: { $0.track.trackID == other.trackID })?.input,
                       input.canAddTrackAssociation(withTrackOf: target, type: kind.rawValue) {
                        input.addTrackAssociation(withTrackOf: target, type: kind.rawValue)
                    }
                }
            }
        }
    }

    /// Quick while someone waits for it, and out of the way of everything else when it goes on behind the scenes.
    static var urgency: DispatchQoS { Task.currentPriority >= .medium ? .userInitiated : .utility }

    /// Picture and sound each at their own pace, since the writer decides which one it needs next.
    private static func copy(
        _ pairs: [(AVAssetWriterInput, AVAssetReaderTrackOutput)], writer: AVAssetWriter, seconds: Double,
        stop: Flag, progress: @escaping @Sendable (Double) -> Void
    ) async {
        let queues = pairs.indices.map { DispatchQueue(label: "shrink-\($0)", qos: urgency) }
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
                            // Some tracks have gaps, which come as empty pieces.
                            return CMSampleBufferGetNumSamples(sample) == 0 || input.append(sample)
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
    final class Flag: @unchecked Sendable {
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

    /// The original may be deleted afterwards, so the result is looked at first. How it looks is judged by `VideoTrial`.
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
        guard Double(bytes) <= (1 - ShrinkPlan.leastSaving) * Double(facts.bytes) else { throw Failure.notSmaller }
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
