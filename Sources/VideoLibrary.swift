import AVFoundation
import ImageIO
import Photos

/// PhotoKit side of making things smaller. Its change block runs on a background queue.
enum VideoLibrary {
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
        let all = await Task.detached { PHAssetResource.assetResources(for: asset) }.value
        guard let finished = all.first(where: { $0.type == .fullSizeVideo }) else { return nil }
        guard hasSpace(for: SizeIndex.bytes(of: finished) ?? 0) else { throw CocoaError(.fileWriteOutOfSpace) }
        let file = try temporaryFile(finished.originalFilename)
        do {
            let options = PHAssetResourceRequestOptions()
            options.isNetworkAccessAllowed = true
            try await PHAssetResourceManager.default().writeData(for: finished, toFile: file, options: options)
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
        await Task.detached {
            guard let asset = PHAsset.fetchAssets(withLocalIdentifiers: [id], options: nil).firstObject else { return nil }
            // An edit adds files, and changing it again changes their size.
            let files = PHAssetResource.assetResources(for: asset)
                .map { "\($0.type.rawValue) \($0.originalFilename) \(SizeIndex.bytes(of: $0) ?? 0)" }.sorted()
            return Traits(
                date: asset.creationDate, latitude: asset.location?.coordinate.latitude,
                longitude: asset.location?.coordinate.longitude, seconds: asset.duration,
                width: asset.pixelWidth, height: asset.pixelHeight, files: files)
        }.value
    }

    /// Free space on this iPhone, including what iOS clears by itself when it is needed. Nil if iOS doesn't tell.
    static var freeSpace: Int64? {
        let folder = FileManager.default.temporaryDirectory
        let free = try? folder.resourceValues(forKeys: [.volumeAvailableCapacityForImportantUsageKey])
            .volumeAvailableCapacityForImportantUsage
        return free.flatMap { $0 > 0 ? $0 : nil }
    }

    /// With some room to spare, because a full iPhone stops working properly.
    static func hasSpace(for bytes: Int64) -> Bool { freeSpace.map { $0 > 2 * bytes + 300_000_000 } ?? true }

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
        let all = await Task.detached { PHAssetResource.assetResources(for: asset) }.value
        guard let photo = all.first(where: { $0.type == .fullSizePhoto }) ?? all.first(where: { $0.type == .photo }) else {
            throw CocoaError(.fileNoSuchFile)
        }
        let original = all.first { $0.type == .photo }?.originalFilename ?? "Photo.HEIC"
        let type = (photo.originalFilename as NSString).pathExtension
        let name = photo.type == .photo
            ? original : ((original as NSString).deletingPathExtension as NSString).appendingPathExtension(type) ?? original
        let file = try temporaryFile(name)
        do {
            let options = PHAssetResourceRequestOptions()
            options.isNetworkAccessAllowed = true
            try await PHAssetResourceManager.default().writeData(for: photo, toFile: file, options: options)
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
        let work = Task.detached(priority: .userInitiated) {
            var found: [String: Parts] = [:]
            for (index, asset) in assets.enumerated() {
                if Task.isCancelled { break }
                autoreleasepool {
                    let all = PHAssetResource.assetResources(for: asset)
                    let isVideo = asset.mediaType == .video
                    let shown = all.first { $0.type == (isVideo ? .fullSizeVideo : .fullSizePhoto) }
                        ?? all.first { $0.type == (isVideo ? .video : .photo) }
                    let parts = Parts(
                        total: all.compactMap(SizeIndex.bytes(of:)).reduce(0, +), shown: shown.flatMap(SizeIndex.bytes(of:)),
                        isEdited: all.contains { $0.type == .adjustmentData })
                    if parts.total > 0 { found[asset.localIdentifier] = parts }
                }
                if index % 20 == 19 { progress(index + 1) }
            }
            return found
        }
        return await withTaskCancellationHandler { await work.value } onCancel: { work.cancel() }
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
        let albums = PHAssetCollection.fetchAssetCollectionsContaining(asset, with: .album, options: nil)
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
        await Task.detached {
            func value(_ key: String, of object: NSObject) -> Any? {
                object.responds(to: NSSelectorFromString(key)) ? object.value(forKey: key) : nil
            }
            guard let asset = PHAsset.fetchAssets(withLocalIdentifiers: [id], options: nil).firstObject else { return Notes() }
            let details = value("extendedMetadata", of: asset) as? NSObject
            return Notes(
                caption: details.flatMap { value("caption", of: $0) as? String } ?? "",
                keywords: details.flatMap { value("keywords", of: $0) as? [String] } ?? [],
                stars: (value("rating", of: asset) as? NSNumber)?.intValue ?? 0)
        }.value
    }

    static func write(_ notes: Notes, to id: String) async {
        await Task.detached {
            guard let asset = PHAsset.fetchAssets(withLocalIdentifiers: [id], options: nil).firstObject else { return }
            try? await PHPhotoLibrary.shared().performChanges {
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
        }.value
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
