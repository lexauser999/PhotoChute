import AVFoundation
import Combine
import Photos
import SwiftUI

/// One video or Live Photo on its way to becoming smaller.
struct ShrinkJob: Identifiable {
    enum Work: Codable, Equatable {
        case video(ShrinkPlan.Level)
        /// A Live Photo without its movement.
        case still
    }

    enum Phase: Equatable {
        case waiting
        case loading(Double?)
        case working(Double)
        case saving
        /// `copy` is the new item. The original can be missing from the trash if iOS doesn't allow deleting it.
        case done(before: Int64, after: Int64, copy: String?, isQueued: Bool)
        case failed(String)
    }

    let id = UUID()
    let item: Item
    let work: Work
    var phase = Phase.waiting

    var isOver: Bool {
        switch phase {
        case .done, .failed: return true
        default: return false
        }
    }

    /// Once the copy is being saved, iOS can't be stopped any more.
    var canStop: Bool { !isOver && phase != .saving }

    /// Loading and encoding take most of the time.
    var progress: Double {
        switch phase {
        case .waiting: return 0
        case .loading(let value): return 0.3 * (value ?? 0)
        case .working(let value): return 0.3 + 0.65 * value
        case .saving: return 0.95
        case .done, .failed: return 1
        }
    }
}

/// Makes items smaller one after another, while the rest of the app stays usable.
@MainActor
final class ShrinkQueue: ObservableObject {
    @Published private(set) var jobs: [ShrinkJob] = [] { didSet { remember() } }
    /// The next one waits until the iPhone has cooled down.
    @Published private(set) var isTooHot = false

    /// Says what became of each one.
    let finished = PassthroughSubject<String, Never>()

    /// Set by the model that owns this.
    weak var model: GalleryModel?
    private var current: (id: UUID, task: Task<Void, Never>)?
    /// iOS may stop the work once the app is left. It then starts again instead of failing.
    private var wasLeft = false

    init() {
        let center = NotificationCenter.default
        center.addObserver(forName: UIApplication.didEnterBackgroundNotification, object: nil, queue: .main) { [weak self] _ in
            Task { @MainActor [weak self] in self?.wasLeft = true }
        }
        for name in [UIApplication.didBecomeActiveNotification, ProcessInfo.thermalStateDidChangeNotification] {
            center.addObserver(forName: name, object: nil, queue: .main) { [weak self] _ in
                Task { @MainActor [weak self] in self?.next() }
            }
        }
    }

    // MARK: Surviving a restart

    private struct Saved: Codable, Equatable {
        let item: String
        let work: ShrinkJob.Work
    }

    private static let savedKey = "shrinkJobs"
    private static let startsKey = "shrinkStarts"
    private var saved: [Saved] = []

    private func remember() {
        let open = jobs.filter { !$0.isOver }.map { Saved(item: $0.item.id, work: $0.work) }
        guard open != saved else { return }
        saved = open
        UserDefaults.standard.set(try? JSONEncoder().encode(open), forKey: Self.savedKey)
    }

    /// A copy that is being added to the library. If the app ends right then, nobody would know what it is.
    struct Checkpoint: Codable {
        let item: String
        var copy = ""
        let before: Int64
        let after: Int64
        let work: ShrinkJob.Work

        private static let key = "shrinkCopy"

        func store() { UserDefaults.standard.set(try? JSONEncoder().encode(self), forKey: Self.key) }
        static func clear() { UserDefaults.standard.removeObject(forKey: key) }
        static var left: Checkpoint? {
            UserDefaults.standard.data(forKey: key).flatMap { try? JSONDecoder().decode(Checkpoint.self, from: $0) }
        }
    }

    /// Carries on with what was left when the app was closed. Call once the library is there.
    func restore() async {
        let defaults = UserDefaults.standard
        if let left = Checkpoint.left {
            // The copy was saved, but the app ended before it took note. Making it again would leave two.
            if let model, let item = model.item(left.item), model.item(left.copy) != nil, !model.hasSmallerCopy(left.item) {
                let isQueued = await model.addSmaller(left.item, before: left.before, after: left.after, copy: left.copy)
                await VideoLibrary.copyNotes(from: left.item, to: left.copy)
                jobs.append(ShrinkJob(item: item, work: left.work, phase: .done(
                    before: left.before, after: left.after, copy: left.copy, isQueued: isQueued)))
            }
            Checkpoint.clear()
        }
        guard let model, !isRunning, let data = defaults.data(forKey: Self.savedKey),
              var open = try? JSONDecoder().decode([Saved].self, from: data), !open.isEmpty else { return }
        // If the first one never gets through, it may be what ends the app. It must not do that forever.
        let starts = defaults.integer(forKey: Self.startsKey) + 1
        if starts > 3 {
            let first = open.removeFirst()
            if let item = model.item(first.item), !model.hasSmallerCopy(first.item) {
                jobs.append(ShrinkJob(item: item, work: first.work, phase: .failed(
                    "PhotoChute was closed several times while it worked on this, so it was left out. You can start it again.")))
            }
        }
        defaults.set(starts > 3 ? 0 : starts, forKey: Self.startsKey)
        for entry in open where !model.hasSmallerCopy(entry.item) {
            if let item = model.item(entry.item) { add([item], entry.work) }
        }
        if !isRunning { defaults.removeObject(forKey: Self.savedKey) }
    }

    var isRunning: Bool { jobs.contains { !$0.isOver } }
    var progress: Double { jobs.isEmpty ? 0 : jobs.reduce(0) { $0 + $1.progress } / Double(jobs.count) }

    /// Its file is still being read, so it can't be deleted yet.
    func isBusy(_ item: String) -> Bool { jobs.contains { $0.item.id == item && !$0.isOver } }

    func add(_ items: [Item], _ work: ShrinkJob.Work) {
        for item in items where !isBusy(item.id) {
            jobs.removeAll { $0.item.id == item.id }
            jobs.append(ShrinkJob(item: item, work: work))
        }
        next()
    }

    func stop(_ id: UUID) {
        guard jobs.first(where: { $0.id == id })?.canStop == true else { return }
        jobs.removeAll { $0.id == id }
        if current?.id == id { current?.task.cancel() }
    }

    func clearFinished() { jobs.removeAll(where: \.isOver) }

    private func next() {
        guard current == nil else { return }
        let state = ProcessInfo.processInfo.thermalState
        let isHot = state == .serious || state == .critical
        let job = jobs.first { $0.phase == .waiting }
        isTooHot = isHot && job != nil
        guard UIApplication.shared.applicationState != .background, !isHot, let job else {
            UIApplication.shared.isIdleTimerDisabled = false
            return
        }
        // The screen going dark would stop the work.
        UIApplication.shared.isIdleTimerDisabled = true
        wasLeft = false
        let background = UIApplication.shared.beginBackgroundTask { [weak self] in
            self?.wasLeft = true
            self?.current?.task.cancel()
        }
        current = (job.id, Task {
            let result = await run(job)
            set(result, for: job.id)
            current = nil
            UIApplication.shared.endBackgroundTask(background)
            UserDefaults.standard.removeObject(forKey: Self.startsKey)
            if case .done(let before, let after, _, let isQueued) = result {
                finished.send("\(sizeText(before)) is now \(sizeText(after))." + (isQueued ? " The original is in the trash." : ""))
            }
            if case .done = result, !jobs.contains(where: { $0.phase == .waiting }) { Haptics.success() }
            next()
        })
    }

    /// Does nothing if the job was stopped, because it has left the list by then.
    private func set(_ phase: ShrinkJob.Phase, for id: UUID) {
        guard let index = jobs.firstIndex(where: { $0.id == id }), jobs[index].phase != phase else { return }
        jobs[index].phase = phase
    }

    private func run(_ job: ShrinkJob) async -> ShrinkJob.Phase {
        set(.loading(nil), for: job.id)
        do {
            switch job.work {
            case .video(let level): return try await shrink(job, level)
            case .still: return try await makeStill(job)
            }
        } catch VideoShrinker.Failure.notSmaller {
            return .failed("This is already compact, so nothing was changed.")
        } catch VideoShrinker.Failure.stereo {
            return .failed("Spatial videos would lose their depth, so they can't be made smaller here.")
        } catch VideoShrinker.Failure.log {
            return .failed("Log videos are made for editing, so they can't be made smaller here.")
        } catch let problem as Problem {
            return wasLeft && problem == .notLoaded ? .waiting : .failed(problem.rawValue)
        } catch {
            return wasLeft ? .waiting : .failed("Nothing was changed. \(error.localizedDescription)")
        }
    }

    private enum Problem: String, Error {
        case notLoaded = "It couldn't be loaded. Check your connection and try again."
        case unknownType = "This kind of file can't be made smaller without changing its type."
        case noSpace = "There isn't enough free space on this iPhone. Empty the trash and Recently Deleted first."
        case changed = "The original was changed in the meantime, so nothing was replaced. You can start again."
    }

    private func shrink(_ job: ShrinkJob, _ level: ShrinkPlan.Level) async throws -> ShrinkJob.Phase {
        let asset = job.item.asset
        let traits = await VideoLibrary.traits(of: asset.localIdentifier)
        let movie = await VideoLibrary.movie(of: asset, allowDownload: true) { value in
            DispatchQueue.main.async { [weak self] in
                if let self, case .loading = self.jobs.first(where: { $0.id == job.id })?.phase { self.set(.loading(value), for: job.id) }
            }
        }
        try Task.checkCancellation()
        guard let movie else { throw Problem.notLoaded }
        let facts = try await VideoShrinker.facts(of: movie, bytes: VideoLibrary.bytes(of: movie.url))
        guard let plan = ShrinkPlan.plan(level, for: facts) else { throw VideoShrinker.Failure.notSmaller }
        let name = await Task.detached { VideoLibrary.name(of: asset) }.value
        guard let type = VideoLibrary.type(of: name) else { throw Problem.unknownType }
        guard VideoLibrary.hasSpace(for: plan.bytes) else { throw Problem.noSpace }
        let file = try VideoLibrary.temporaryFile(name)
        defer { try? FileManager.default.removeItem(at: file.deletingLastPathComponent()) }
        set(.working(0), for: job.id)
        try await VideoShrinker.shrink(
            movie, facts: facts, plan: plan, to: file, type: type, date: asset.creationDate
        ) { value in
            DispatchQueue.main.async { [weak self] in
                if let self, case .working = self.jobs.first(where: { $0.id == job.id })?.phase { self.set(.working(value), for: job.id) }
            }
        }
        return try await finish(job, file: file, name: name, before: facts.bytes, traits: traits)
    }

    /// The photo itself is copied as it is, so it loses nothing but the movement and the sound.
    private func makeStill(_ job: ShrinkJob) async throws -> ShrinkJob.Phase {
        let asset = job.item.asset
        let traits = await VideoLibrary.traits(of: asset.localIdentifier)
        guard let before = await SizeIndex.shared.sizes(of: [asset])[asset.localIdentifier] else { throw Problem.notLoaded }
        guard VideoLibrary.hasSpace(for: before) else { throw Problem.noSpace }
        let (file, name) = try await VideoLibrary.still(of: asset)
        defer { try? FileManager.default.removeItem(at: file.deletingLastPathComponent()) }
        guard VideoLibrary.bytes(of: file) < before else { throw VideoShrinker.Failure.notSmaller }
        return try await finish(job, file: file, name: name, before: before, traits: traits)
    }

    private func finish(
        _ job: ShrinkJob, file: URL, name: String, before: Int64, traits: VideoLibrary.Traits?
    ) async throws -> ShrinkJob.Phase {
        let asset = job.item.asset
        let after = VideoLibrary.bytes(of: file)
        // Someone may have trimmed or moved the original while this was running.
        guard let traits, await VideoLibrary.traits(of: asset.localIdentifier) == traits else { throw Problem.changed }
        try Task.checkCancellation()
        set(.saving, for: job.id)
        let isFavourite = model.map { model in model.item(asset.localIdentifier).map(model.isFavourite) ?? false } ?? false
        let checkpoint = Checkpoint(item: asset.localIdentifier, before: before, after: after, work: job.work)
        // After an error there is no copy, so there is nothing to remember.
        defer { Checkpoint.clear() }
        let copy = try await VideoLibrary.save(
            file, as: job.work == .still ? .photo : .video, named: name, like: asset, isFavourite: isFavourite
        ) { id in
            var checkpoint = checkpoint
            checkpoint.copy = id
            checkpoint.store()
        }
        let isQueued = await model?.addSmaller(asset.localIdentifier, before: before, after: after, copy: copy) ?? false
        if let copy { await VideoLibrary.copyNotes(from: asset.localIdentifier, to: copy) }
        return .done(before: before, after: after, copy: copy, isQueued: isQueued)
    }
}

/// PhotoKit side of making things smaller. Its change block runs on a background queue.
enum VideoLibrary {
    /// Edits are included. The file is only read, never changed. Nil if it is only in iCloud and may not be loaded.
    static func movie(
        of asset: PHAsset, allowDownload: Bool, isOriginal: Bool = false,
        progress: @escaping @Sendable (Double) -> Void = { _ in }
    ) async -> AVURLAsset? {
        let answer = Answer()
        return await withTaskCancellationHandler {
            await withCheckedContinuation { (done: CheckedContinuation<AVURLAsset?, Never>) in
                guard answer.begin(done) else { return }
                let options = PHVideoRequestOptions()
                options.version = isOriginal ? .original : .current
                options.deliveryMode = .highQualityFormat
                options.isNetworkAccessAllowed = allowDownload
                options.progressHandler = { value, _, _, _ in progress(value) }
                answer.request = PHImageManager.default().requestAVAsset(forVideo: asset, options: options) { movie, _, _ in
                    answer.finish(movie as? AVURLAsset)
                }
            }
        } onCancel: { answer.cancel() }
    }

    /// As it was recorded, so slow motion tells its real number. From iCloud, only as much as needed is read.
    static func frameRate(of asset: PHAsset, allowDownload: Bool) async -> Double? {
        var found: AVAsset? = await movie(of: asset, allowDownload: false, isOriginal: true)
        if found == nil, allowDownload {
            let options = PHVideoRequestOptions()
            options.version = .original
            options.deliveryMode = .automatic
            options.isNetworkAccessAllowed = true
            let streamed: Streamed = await withCheckedContinuation { done in
                PHImageManager.default().requestPlayerItem(forVideo: asset, options: options) { item, _ in
                    done.resume(returning: Streamed(asset: item?.asset))
                }
            }
            found = streamed.asset
        }
        guard let picture = try? await found?.loadTracks(withMediaType: .video).first,
              let rate = try? await picture.load(.nominalFrameRate) else { return nil }
        return Double(rate)
    }

    private struct Streamed: @unchecked Sendable { let asset: AVAsset? }

    /// Answers exactly once, also if iOS stays silent after a request was cancelled.
    private final class Answer: @unchecked Sendable {
        private let lock = NSLock()
        private var done: CheckedContinuation<AVURLAsset?, Never>?
        private var isOver = false
        private var id: PHImageRequestID?

        var request: PHImageRequestID? {
            get { lock.withLock { id } }
            set {
                let isLate = lock.withLock { id = newValue; return isOver }
                if isLate, let newValue { PHImageManager.default().cancelImageRequest(newValue) }
            }
        }

        /// Returns false if it was cancelled before it began.
        func begin(_ continuation: CheckedContinuation<AVURLAsset?, Never>) -> Bool {
            let isLate: Bool = lock.withLock {
                if !isOver { done = continuation }
                return isOver
            }
            if isLate { continuation.resume(returning: nil) }
            return !isLate
        }

        func finish(_ movie: AVURLAsset?) {
            let waiting: CheckedContinuation<AVURLAsset?, Never>? = lock.withLock {
                isOver = true
                defer { done = nil }
                return done
            }
            waiting?.resume(returning: movie)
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

    static func isEdited(_ asset: PHAsset) async -> Bool {
        await Task.detached { PHAssetResource.assetResources(for: asset).contains { $0.type == .adjustmentData } }.value
    }

    /// With some room to spare, because a full iPhone stops working properly.
    static func hasSpace(for bytes: Int64) -> Bool {
        let folder = FileManager.default.temporaryDirectory
        guard let free = try? folder.resourceValues(forKeys: [.volumeAvailableCapacityForImportantUsageKey])
            .volumeAvailableCapacityForImportantUsage, free > 0 else { return true }
        return free > 2 * bytes + 300_000_000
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

    /// How large a Live Photo is, and how large without its movement.
    static func stillSizes(of asset: PHAsset) async -> (before: Int64, after: Int64)? {
        guard let before = await SizeIndex.shared.sizes(of: [asset])[asset.localIdentifier] else { return nil }
        let after = await Task.detached { stillResource(of: asset).flatMap { SizeIndex.bytes(of: $0) } }.value
        return after.flatMap { $0 < before ? (before, $0) : nil }
    }

    /// With edits if there are any.
    private static func stillResource(of asset: PHAsset) -> PHAssetResource? {
        let all = PHAssetResource.assetResources(for: asset)
        return all.first { $0.type == .fullSizePhoto } ?? all.first { $0.type == .photo }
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
        await Task.detached {
            func asset(_ id: String) -> PHAsset? { PHAsset.fetchAssets(withLocalIdentifiers: [id], options: nil).firstObject }
            func value(_ key: String, of object: NSObject) -> Any? {
                object.responds(to: NSSelectorFromString(key)) ? object.value(forKey: key) : nil
            }
            guard let old = asset(original), let new = asset(copy) else { return }
            let details = value("extendedMetadata", of: old) as? NSObject
            let caption = details.flatMap { value("caption", of: $0) as? String } ?? ""
            let keywords = details.flatMap { value("keywords", of: $0) as? [String] } ?? []
            let stars = (value("rating", of: old) as? NSNumber)?.intValue ?? 0
            guard !caption.isEmpty || !keywords.isEmpty || stars != 0 else { return }
            try? await PHPhotoLibrary.shared().performChanges {
                let request = PHAssetChangeRequest(for: new)
                if !caption.isEmpty, request.responds(to: NSSelectorFromString("setCaption:")) {
                    request.setValue(caption, forKey: "caption")
                }
                if stars != 0, request.responds(to: NSSelectorFromString("setRating:")) {
                    request.setValue(NSNumber(value: stars), forKey: "rating")
                }
                let add = NSSelectorFromString("addKeyword:")
                if request.responds(to: add) { for word in keywords { request.perform(add, with: word) } }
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
