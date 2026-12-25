import AVFoundation
import Photos
import SwiftUI

/// One video on its way to becoming smaller.
struct ShrinkJob: Identifiable {
    enum Phase: Equatable {
        case waiting
        case loading(Double?)
        case working(Double)
        case saving
        case done(before: Int64, after: Int64)
        case failed(String)
    }

    let item: Item
    let level: ShrinkPlan.Level
    var phase = Phase.waiting
    var id: String { item.id }

    var isOver: Bool {
        switch phase {
        case .done, .failed: return true
        default: return false
        }
    }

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

/// Makes videos smaller one after another, while the rest of the app stays usable.
@MainActor
final class ShrinkQueue: ObservableObject {
    @Published private(set) var jobs: [ShrinkJob] = []

    /// Set by the model that owns this.
    weak var model: GalleryModel?
    private var current: (id: String, task: Task<Void, Never>)?
    /// iOS may stop the work once the app is left. It then starts again instead of failing.
    private var wasLeft = false

    init() {
        let center = NotificationCenter.default
        center.addObserver(forName: UIApplication.didEnterBackgroundNotification, object: nil, queue: .main) { [weak self] _ in
            Task { @MainActor [weak self] in self?.wasLeft = true }
        }
        center.addObserver(forName: UIApplication.didBecomeActiveNotification, object: nil, queue: .main) { [weak self] _ in
            Task { @MainActor [weak self] in self?.next() }
        }
    }

    var isRunning: Bool { jobs.contains { !$0.isOver } }
    var progress: Double { jobs.isEmpty ? 0 : jobs.reduce(0) { $0 + $1.progress } / Double(jobs.count) }

    /// Its file is still being read, so it can't be deleted yet.
    func isBusy(_ id: String) -> Bool { jobs.contains { $0.id == id && !$0.isOver } }

    func add(_ item: Item, _ level: ShrinkPlan.Level) {
        guard !isBusy(item.id) else { return }
        jobs.removeAll { $0.id == item.id }
        jobs.append(ShrinkJob(item: item, level: level))
        next()
    }

    func stop(_ id: String) {
        jobs.removeAll { $0.id == id }
        if current?.id == id { current?.task.cancel() }
    }

    func clearFinished() { jobs.removeAll(where: \.isOver) }

    private func next() {
        guard current == nil else { return }
        guard UIApplication.shared.applicationState != .background, let job = jobs.first(where: { $0.phase == .waiting }) else {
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
            let result = await work(on: job)
            set(result, for: job.id)
            current = nil
            UIApplication.shared.endBackgroundTask(background)
            if case .done = result { Haptics.success() }
            next()
        })
    }

    /// Does nothing if the job was stopped, because it has left the list by then.
    private func set(_ phase: ShrinkJob.Phase, for id: String) {
        guard let index = jobs.firstIndex(where: { $0.id == id }), jobs[index].phase != phase else { return }
        // In steps, so the screen isn't redrawn for every frame of the video.
        if case .working(let old) = jobs[index].phase, case .working(let new) = phase, new - old < 0.01 { return }
        jobs[index].phase = phase
    }

    private func work(on job: ShrinkJob) async -> ShrinkJob.Phase {
        let id = job.id
        let asset = job.item.asset
        set(.loading(nil), for: id)
        do {
            let movie = await VideoLibrary.movie(of: asset, allowDownload: true) { value in
                DispatchQueue.main.async { [weak self] in
                    if let self, case .loading = self.jobs.first(where: { $0.id == id })?.phase { self.set(.loading(value), for: id) }
                }
            }
            try Task.checkCancellation()
            guard let movie else {
                return wasLeft ? .waiting : .failed("The video couldn't be loaded. Check your connection and try again.")
            }
            let facts = try await VideoShrinker.facts(of: movie, bytes: VideoLibrary.bytes(of: movie.url))
            let plans = ShrinkPlan.all(for: facts)
            // A video from iCloud can turn out more compact than expected.
            guard let plan = plans.first(where: { $0.level == job.level }) ?? plans.last else { throw VideoShrinker.Failure.notSmaller }
            let name = await Task.detached { VideoLibrary.name(of: asset) }.value
            guard let type = VideoLibrary.type(of: name) else {
                return .failed("This kind of file can't be made smaller without changing its type.")
            }
            let file = try VideoLibrary.temporaryFile(name)
            defer { try? FileManager.default.removeItem(at: file.deletingLastPathComponent()) }
            set(.working(0), for: id)
            try await VideoShrinker.shrink(
                movie, facts: facts, plan: plan, to: file, type: type, date: asset.creationDate
            ) { value in
                DispatchQueue.main.async { [weak self] in
                    if let self, case .working = self.jobs.first(where: { $0.id == id })?.phase { self.set(.working(value), for: id) }
                }
            }
            let after = VideoLibrary.bytes(of: file)
            try Task.checkCancellation()
            set(.saving, for: id)
            let isFavourite = model?.item(id).map { model?.isFavourite($0) ?? false } ?? job.item.info.isFavourite
            try await VideoLibrary.save(file, named: name, like: asset, isFavourite: isFavourite)
            model?.queueOriginal(id)
            return .done(before: facts.bytes, after: after)
        } catch VideoShrinker.Failure.notSmaller {
            return .failed("This video is already compact, so nothing was changed.")
        } catch VideoShrinker.Failure.stereo {
            return .failed("Spatial videos would lose their depth, so they can't be made smaller here.")
        } catch {
            return wasLeft ? .waiting : .failed("Nothing was changed. \(error.localizedDescription)")
        }
    }
}

/// PhotoKit side of making a video smaller. Its change block runs on a background queue.
enum VideoLibrary {
    /// Edits are included. The file is only read, never changed. Nil if it is only in iCloud and may not be loaded.
    static func movie(
        of asset: PHAsset, allowDownload: Bool, progress: @escaping @Sendable (Double) -> Void = { _ in }
    ) async -> AVURLAsset? {
        let answer = Answer()
        return await withTaskCancellationHandler {
            await withCheckedContinuation { (done: CheckedContinuation<AVURLAsset?, Never>) in
                guard answer.begin(done) else { return }
                let options = PHVideoRequestOptions()
                options.version = .current
                options.deliveryMode = .highQualityFormat
                options.isNetworkAccessAllowed = allowDownload
                options.progressHandler = { value, _, _, _ in progress(value) }
                answer.request = PHImageManager.default().requestAVAsset(forVideo: asset, options: options) { movie, _, _ in
                    answer.finish(movie as? AVURLAsset)
                }
            }
        } onCancel: { answer.cancel() }
    }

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

    /// iOS can't replace a video in place, so this adds a new one with the same details, in the same albums.
    static func save(_ file: URL, named name: String, like asset: PHAsset, isFavourite: Bool) async throws {
        let albums = PHAssetCollection.fetchAssetCollectionsContaining(asset, with: .album, options: nil)
        try await PHPhotoLibrary.shared().performChanges {
            let request = PHAssetCreationRequest.forAsset()
            let options = PHAssetResourceCreationOptions()
            options.originalFilename = name
            options.shouldMoveFile = true
            request.addResource(with: .video, fileURL: file, options: options)
            request.creationDate = asset.creationDate
            request.location = asset.location
            request.isFavorite = isFavourite
            guard let new = request.placeholderForCreatedAsset else { return }
            albums.enumerateObjects { album, _, _ in
                if album.assetCollectionSubtype == .albumRegular, album.canPerform(.addContent) {
                    PHAssetCollectionChangeRequest(for: album)?.addAssets([new] as NSArray)
                }
            }
        }
    }
}
