import AVFoundation
import ImageIO
import Photos

/// The photo library answers many questions only after asking another process, and lets its caller wait for that.
/// On the few threads that Swift shares among everything, this can bring the very work it waits for to a standstill.
enum Aside {
    private static let queue = DispatchQueue(label: "library", qos: .userInitiated, attributes: .concurrent)

    static func run<Value: Sendable>(_ work: @escaping @Sendable () -> Value) async -> Value {
        await withCheckedContinuation { done in queue.async { done.resume(returning: work()) } }
    }
}

/// PhotoKit side of making things smaller. Its change block runs on a background queue.
enum VideoLibrary {
    /// iOS sometimes never says whether a file was loaded, and goes on loading after it was asked to stop.
    /// So this stops waiting by itself, when it is cancelled or nothing happened for two minutes.
    static func load(_ resource: PHAssetResource, to file: URL) async throws {
        let wait = Wait()
        let options = PHAssetResourceRequestOptions()
        options.isNetworkAccessAllowed = true
        options.progressHandler = { _ in wait.goOn() }
        let watch = Task {
            // Counted instead of timed, since the app may have been asleep in between.
            while !Task.isCancelled {
                try await Task.sleep(nanoseconds: 5_000_000_000)
                wait.tick()
            }
        }
        defer { watch.cancel() }
        try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { (done: CheckedContinuation<Void, Error>) in
                guard wait.begin(done) else { return }
                PHAssetResourceManager.default().writeData(for: resource, toFile: file, options: options) { wait.finish($0) }
            }
        } onCancel: { wait.finish(CancellationError()) }
    }

    struct NoAnswer: LocalizedError {
        var errorDescription: String? { "iOS didn't hand over the file. Reopen PhotoChute and try again." }
    }

    /// Answers exactly once.
    private final class Wait: @unchecked Sendable {
        private let lock = NSLock()
        private var done: CheckedContinuation<Void, Error>?
        private var isOver = false
        private var ticks = 0

        /// Returns false if it was cancelled before it began.
        func begin(_ continuation: CheckedContinuation<Void, Error>) -> Bool {
            let isLate: Bool = lock.withLock {
                if !isOver { done = continuation }
                return isOver
            }
            if isLate { continuation.resume(throwing: CancellationError()) }
            return !isLate
        }

        func goOn() { lock.withLock { ticks = 0 } }

        func tick() {
            let isSilent = lock.withLock { ticks += 1; return ticks > 24 }
            if isSilent { finish(NoAnswer()) }
        }

        func finish(_ error: Error?) {
            let waiting: CheckedContinuation<Void, Error>? = lock.withLock {
                isOver = true
                defer { done = nil }
                return done
            }
            if let error { waiting?.resume(throwing: error) } else { waiting?.resume() }
        }
    }

    /// Edits are included. The file is only read, never changed. Nil if it is only in iCloud and may not be loaded.
    static func movie(
        of asset: PHAsset, allowDownload: Bool, isOriginal: Bool = false,
        progress: @escaping @Sendable (Double) -> Void = { _ in }
    ) async -> AVURLAsset? {
        let options = PHVideoRequestOptions()
        options.version = isOriginal ? .original : .current
        options.deliveryMode = .highQualityFormat
        options.isNetworkAccessAllowed = allowDownload
        options.progressHandler = { value, _, _, _ in progress(value) }
        return await Answer.wait { answer in
            PHImageManager.default().requestAVAsset(forVideo: asset, options: options) { movie, _, _ in answer.finish(movie) }
        } as? AVURLAsset
    }

    /// The finished version of a cinematic video, with its blur, as a file of its own. For when iOS only hands over
    /// the one with separate depth. Whoever asks has to delete it.
    static func finishedMovie(of asset: PHAsset) async throws -> AVURLAsset? {
        let all = await Aside.run { PHAssetResource.assetResources(for: asset) }
        guard let finished = all.first(where: { $0.type == .fullSizeVideo }) else { return nil }
        guard await hasSpace(for: SizeIndex.bytes(of: finished) ?? 0) else { throw CocoaError(.fileWriteOutOfSpace) }
        let file = try temporaryFile(finished.originalFilename)
        do {
            try await load(finished, to: file)
        } catch {
            try? FileManager.default.removeItem(at: file.deletingLastPathComponent())
            throw error
        }
        return AVURLAsset(url: file)
    }

    /// As it was recorded, so slow motion tells its real number. From iCloud, only as much as needed is read.
    /// Stops waiting after a while, because iOS can stay silent.
    static func frameRate(of asset: PHAsset, allowDownload: Bool) async -> Double? {
        var found: AVAsset? = await movie(of: asset, allowDownload: false, isOriginal: true)
        if found == nil, allowDownload, !Task.isCancelled {
            let options = PHVideoRequestOptions()
            options.version = .original
            options.deliveryMode = .automatic
            options.isNetworkAccessAllowed = true
            found = await Answer.wait(within: 20) { answer in
                PHImageManager.default().requestPlayerItem(forVideo: asset, options: options) { item, _ in answer.finish(item?.asset) }
            }
        }
        guard let picture = try? await found?.loadTracks(withMediaType: .video).first,
              let rate = try? await picture.load(.nominalFrameRate) else { return nil }
        return Double(rate)
    }

    /// Answers exactly once, also if iOS stays silent after a request was cancelled.
    private final class Answer: @unchecked Sendable {
        private struct Found: @unchecked Sendable { let movie: AVAsset? }

        private let lock = NSLock()
        private var done: CheckedContinuation<Found, Never>?
        private var isOver = false
        private var id: PHImageRequestID?

        static func wait(within seconds: Double? = nil, for ask: (Answer) -> PHImageRequestID) async -> AVAsset? {
            let answer = Answer()
            let timer = seconds.map { seconds in
                Task {
                    try await Task.sleep(nanoseconds: UInt64(seconds * 1_000_000_000))
                    answer.cancel()
                }
            }
            defer { timer?.cancel() }
            return await withTaskCancellationHandler {
                await withCheckedContinuation { (done: CheckedContinuation<Found, Never>) in
                    if answer.begin(done) { answer.request = ask(answer) }
                }
            } onCancel: { answer.cancel() }.movie
        }

        private var request: PHImageRequestID? {
            get { lock.withLock { id } }
            set {
                let isLate = lock.withLock { id = newValue; return isOver }
                if isLate, let newValue { PHImageManager.default().cancelImageRequest(newValue) }
            }
        }

        /// Returns false if it was cancelled before it began.
        private func begin(_ continuation: CheckedContinuation<Found, Never>) -> Bool {
            let isLate: Bool = lock.withLock {
                if !isOver { done = continuation }
                return isOver
            }
            if isLate { continuation.resume(returning: Found(movie: nil)) }
            return !isLate
        }

        func finish(_ movie: AVAsset?) {
            let waiting: CheckedContinuation<Found, Never>? = lock.withLock {
                isOver = true
                defer { done = nil }
                return done
            }
            waiting?.resume(returning: Found(movie: movie))
        }

        func cancel() {
            if let request { PHImageManager.default().cancelImageRequest(request) }
            finish(nil)
        }
    }

    /// What a copy takes over. If any of it changes meanwhile, the copy is out of date.
    struct Traits: Equatable {
        let date: Date?
        let latitude: Double?
        let longitude: Double?
        let seconds: Double
        let width: Int
        let height: Int
        let files: [String]
    }

    static func traits(of id: String) async -> Traits? {
        await Aside.run {
            guard let asset = PHAsset.fetchAssets(withLocalIdentifiers: [id], options: nil).firstObject else { return nil }
            // An edit adds files, and changing it again changes their size.
            let files = PHAssetResource.assetResources(for: asset)
                .map { "\($0.type.rawValue) \($0.originalFilename) \(SizeIndex.bytes(of: $0) ?? 0)" }.sorted()
            return Traits(
                date: asset.creationDate, latitude: asset.location?.coordinate.latitude,
                longitude: asset.location?.coordinate.longitude, seconds: asset.duration,
                width: asset.pixelWidth, height: asset.pixelHeight, files: files)
        }
    }

    /// Free space on this iPhone, including what iOS clears by itself when it is needed. Nil if iOS doesn't tell.
    /// iOS adds that up first, which can take a while.
    static func freeSpace() async -> Int64? {
        await Aside.run {
            let folder = FileManager.default.temporaryDirectory
            let free = try? folder.resourceValues(forKeys: [.volumeAvailableCapacityForImportantUsageKey])
                .volumeAvailableCapacityForImportantUsage
            return free.flatMap { $0 > 0 ? $0 : nil }
        }
    }

    /// With some room to spare, because a full iPhone stops working properly.
    static func hasSpace(for bytes: Int64) async -> Bool {
        await freeSpace().map { $0 > 2 * bytes + 300_000_000 } ?? true
    }

    /// Judged by what the library knows, without opening the file.
    static func roughFacts(_ asset: PHAsset, _ parts: Parts, rate: Double?) -> VideoFacts {
        VideoFacts(
            width: asset.pixelWidth, height: asset.pixelHeight, framesPerSecond: rate ?? 30, seconds: asset.duration,
            bytes: parts.shown ?? parts.total, otherRate: 200_000, total: parts.total)
    }

    /// Slow motion and spatial videos would lose their effect. A cinematic one keeps its blur, as an ordinary video.
    static func canShrink(_ asset: PHAsset) -> Bool {
        asset.mediaSubtypes.isDisjoint(with: [.videoHighFrameRate, .spatialMedia])
    }

    /// The photo of a Live Photo, with edits if there are any, under its own name.
    static func still(of asset: PHAsset) async throws -> (file: URL, name: String) {
        let all = await Aside.run { PHAssetResource.assetResources(for: asset) }
        guard let photo = all.first(where: { $0.type == .fullSizePhoto }) ?? all.first(where: { $0.type == .photo }) else {
            throw CocoaError(.fileNoSuchFile)
        }
        let original = all.first { $0.type == .photo }?.originalFilename ?? "Photo.HEIC"
        let type = (photo.originalFilename as NSString).pathExtension
        let name = photo.type == .photo
            ? original : ((original as NSString).deletingPathExtension as NSString).appendingPathExtension(type) ?? original
        let file = try temporaryFile(name)
        do {
            try await load(photo, to: file)
            // Read back, because the original goes to the trash afterwards.
            guard let source = CGImageSourceCreateWithURL(file as CFURL, nil), CGImageSourceGetStatus(source) == .statusComplete,
                  CGImageSourceCreateThumbnailAtIndex(source, 0, [
                      kCGImageSourceCreateThumbnailFromImageAlways: true, kCGImageSourceThumbnailMaxPixelSize: 256,
                  ] as CFDictionary) != nil else { throw CocoaError(.fileReadCorruptFile) }
        } catch {
            try? FileManager.default.removeItem(at: file.deletingLastPathComponent())
            throw error
        }
        return (file, name)
    }

    /// What an item consists of, in bytes.
    struct Parts {
        /// Everything together.
        var total: Int64 = 0
        /// The photo or video as it looks now, with edits if there are any. Without the movement of a Live Photo.
        var shown: Int64?
        var isEdited = false
    }

    /// Tells how many are done every now and then, since a large selection takes a moment. Leaves out what iOS doesn't tell.
    static func parts(
        of assets: [PHAsset], progress: @escaping @Sendable (Int) -> Void = { _ in }
    ) async -> [String: Parts] {
        var found: [String: Parts] = [:]
        for start in stride(from: 0, to: assets.count, by: 20) where !Task.isCancelled {
            let some = Array(assets[start..<min(start + 20, assets.count)])
            let read = await Aside.run { some.map { asset in autoreleasepool { parts(of: asset) } } }
            for (asset, parts) in zip(some, read) where parts.total > 0 { found[asset.localIdentifier] = parts }
            if start + some.count < assets.count { progress(start + some.count) }
        }
        return found
    }

    private static func parts(of asset: PHAsset) -> Parts {
        let all = PHAssetResource.assetResources(for: asset)
        let isVideo = asset.mediaType == .video
        let shown = all.first { $0.type == (isVideo ? .fullSizeVideo : .fullSizePhoto) }
            ?? all.first { $0.type == (isVideo ? .video : .photo) }
        return Parts(
            total: all.compactMap(SizeIndex.bytes(of:)).reduce(0, +), shown: shown.flatMap(SizeIndex.bytes(of:)),
            isEdited: all.contains { $0.type == .adjustmentData })
    }

    static func bytes(of file: URL) -> Int64 {
        Int64((try? file.resourceValues(forKeys: [.fileSizeKey]))?.fileSize ?? 0)
    }

    static func name(of asset: PHAsset) -> String {
        PHAssetResource.assetResources(for: asset).first { $0.type == .video }?.originalFilename ?? "Video.MOV"
    }

    /// The same type as before, so the name stays true.
    static func type(of name: String) -> AVFileType? {
        switch (name as NSString).pathExtension.lowercased() {
        case "mov", "qt": return .mov
        case "mp4": return .mp4
        case "m4v": return .m4v
        default: return nil
        }
    }

    static func temporaryFile(_ name: String) throws -> URL {
        let folder = ShareExport.folder.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        return folder.appendingPathComponent("video").appendingPathExtension((name as NSString).pathExtension)
    }

    /// iOS can't replace an item in place, so this adds a new one with the same details, in the same albums.
    /// Returns its identifier, which `willSave` is told before anything is saved.
    static func save(
        _ file: URL, as type: PHAssetResourceType, named name: String, like asset: PHAsset, isFavourite: Bool,
        willSave: @escaping @Sendable (String) -> Void
    ) async throws -> String? {
        let albums = await Aside.run { PHAssetCollection.fetchAssetCollectionsContaining(asset, with: .album, options: nil) }
        let created = Created()
        try await PHPhotoLibrary.shared().performChanges {
            let request = PHAssetCreationRequest.forAsset()
            let options = PHAssetResourceCreationOptions()
            options.originalFilename = name
            options.shouldMoveFile = true
            request.addResource(with: type, fileURL: file, options: options)
            request.creationDate = asset.creationDate
            request.location = asset.location
            request.isFavorite = isFavourite
            guard let new = request.placeholderForCreatedAsset else { return }
            created.id = new.localIdentifier
            willSave(new.localIdentifier)
            albums.enumerateObjects { album, _, _ in
                if album.assetCollectionSubtype == .albumRegular, album.canPerform(.addContent) {
                    PHAssetCollectionChangeRequest(for: album)?.addAssets([new] as NSArray)
                }
            }
        }
        return created.id
    }

    /// Caption, keywords and stars, which apps can only read and write since iOS 27. The tools this is built with
    /// don't know them yet, so everything is asked for by name, and only used if it is there.
    /// On its own and after the copy was saved, so that nothing here can harm the copy.
    static func copyNotes(from original: String, to copy: String) async {
        let notes = await self.notes(of: original)
        if !notes.isEmpty { await write(notes, to: copy) }
    }

    struct Notes: Equatable {
        var caption = ""
        var keywords: [String] = []
        var stars = 0
        var isEmpty: Bool { self == Notes() }
    }

    /// Empty before iOS 27.
    static func notes(of id: String) async -> Notes {
        await Aside.run {
            func value(_ key: String, of object: NSObject) -> Any? {
                object.responds(to: NSSelectorFromString(key)) ? object.value(forKey: key) : nil
            }
            guard let asset = PHAsset.fetchAssets(withLocalIdentifiers: [id], options: nil).firstObject else { return Notes() }
            let details = value("extendedMetadata", of: asset) as? NSObject
            return Notes(
                caption: details.flatMap { value("caption", of: $0) as? String } ?? "",
                keywords: details.flatMap { value("keywords", of: $0) as? [String] } ?? [],
                stars: (value("rating", of: asset) as? NSNumber)?.intValue ?? 0)
        }
    }

    static func write(_ notes: Notes, to id: String) async {
        try? await PHPhotoLibrary.shared().performChanges {
            guard let asset = PHAsset.fetchAssets(withLocalIdentifiers: [id], options: nil).firstObject else { return }
            let request = PHAssetChangeRequest(for: asset)
            if !notes.caption.isEmpty, request.responds(to: NSSelectorFromString("setCaption:")) {
                request.setValue(notes.caption, forKey: "caption")
            }
            if notes.stars != 0, request.responds(to: NSSelectorFromString("setRating:")) {
                request.setValue(NSNumber(value: notes.stars), forKey: "rating")
            }
            let add = NSSelectorFromString("addKeyword:")
            if request.responds(to: add) { for word in notes.keywords { request.perform(add, with: word) } }
        }
    }

    static var canCopyNotes: Bool {
        PHAsset.instancesRespond(to: NSSelectorFromString("extendedMetadata"))
            && ["setCaption:", "setRating:", "addKeyword:"].allSatisfy {
                PHAssetChangeRequest.instancesRespond(to: NSSelectorFromString($0))
            }
    }

    /// Frame rates of videos that are on the phone, as many as can be read in a few seconds.
    static func frameRates(of assets: [PHAsset], within seconds: Double) async -> [String: Double] {
        let end = Date().addingTimeInterval(seconds)
        var found: [String: Double] = [:]
        for start in stride(from: 0, to: assets.count, by: 6) where Date() < end && !Task.isCancelled {
            await withTaskGroup(of: (String, Double?).self) { group in
                for asset in assets[start..<min(start + 6, assets.count)] {
                    group.addTask { (asset.localIdentifier, await frameRate(of: asset, allowDownload: false)) }
                }
                for await (id, rate) in group { found[id] = rate }
            }
        }
        return found
    }

    /// Written inside the change block and only read once that is over.
    private final class Created: @unchecked Sendable { var id: String? }
}
