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
    /// It didn't work with the app closed, so it isn't tried again before someone comes back.
    private var hasStoppedOutside = false
    private let outside = BackgroundWork.shared

    init() {
        let center = NotificationCenter.default
        center.addObserver(forName: UIApplication.didEnterBackgroundNotification, object: nil, queue: .main) { [weak self] _ in
            Task { @MainActor [weak self] in
                guard let self else { return }
                self.wasLeft = true
                if self.current != nil { self.outside.left(self.progress) }
            }
        }
        center.addObserver(forName: UIApplication.didBecomeActiveNotification, object: nil, queue: .main) { [weak self] _ in
            Task { @MainActor [weak self] in
                guard let self else { return }
                self.hasStoppedOutside = false
                self.outside.cameBack(self.progress, isRunning: self.current != nil)
                // Whoever comes back and leaves again wants it to go on once more.
                if self.isRunning { self.outside.begin(text: self.summary) }
            }
        }
        outside.onStop = { [weak self] in
            guard let self else { return }
            self.hasStoppedOutside = true
            if UIApplication.shared.applicationState == .background { self.current?.task.cancel() }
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
        outside.show(progress, text: summary)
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
    /// For the Lock Screen.
    private var summary: String {
        let done = jobs.filter(\.isOver).count
        return jobs.count == 1 ? jobs[0].item.moment : "\(min(done + 1, jobs.count).formatted()) of \(jobs.count.formatted())"
    }
    var progress: Double { jobs.isEmpty ? 0 : jobs.reduce(0) { $0 + $1.progress } / Double(jobs.count) }

    /// Its file is still being read, so it can't be deleted yet.
    func isBusy(_ item: String) -> Bool { jobs.contains { $0.item.id == item && !$0.isOver } }

    func add(_ items: [Item], _ work: ShrinkJob.Work) {
        for item in items where !isBusy(item.id) {
            jobs.removeAll { $0.item.id == item.id }
            jobs.append(ShrinkJob(item: item, work: work))
        }
        // Only something someone just started may go on after the app was left.
        if isRunning { outside.begin(text: summary) }
        next()
    }

    /// Once more, after something went wrong.
    func retry(_ job: ShrinkJob) {
        guard let item = model?.item(job.item.id) else { return dismiss(job.id) }
        add([item], job.work)
    }

    func dismiss(_ id: UUID) { jobs.removeAll { $0.id == id && $0.isOver } }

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
        if job == nil { outside.end() }
        let mayRun = UIApplication.shared.applicationState != .background || (outside.isActive && !hasStoppedOutside)
        guard mayRun, !isHot, let job else {
            UIApplication.shared.isIdleTimerDisabled = false
            return
        }
        // The screen going dark would stop the work.
        UIApplication.shared.isIdleTimerDisabled = true
        wasLeft = UIApplication.shared.applicationState == .background
        let hold = Hold()
        hold.begin { [weak self] in
            // With the newer way of going on, this short one isn't needed any more.
            if self?.outside.isActive == true { return hold.end() }
            self?.wasLeft = true
            self?.current?.task.cancel()
        }
        current = (job.id, Task {
            let result = await run(job)
            if case .waiting = result, UIApplication.shared.applicationState == .background {
                hasStoppedOutside = true
                outside.end(isDone: false)
            }
            set(result, for: job.id)
            current = nil
            hold.end()
            UserDefaults.standard.removeObject(forKey: Self.startsKey)
            if case .done(let before, let after, _, let isQueued) = result {
                finished.send("\(sizeText(before)) is now \(sizeText(after))." + (isQueued ? " The original is in the trash." : ""))
            }
            if case .done = result, !jobs.contains(where: { $0.phase == .waiting }) { Haptics.success() }
            next()
        })
    }

    /// The few seconds iOS always gives to finish something.
    @MainActor
    private final class Hold {
        private var id = UIBackgroundTaskIdentifier.invalid

        func begin(_ onEnd: @escaping @MainActor () -> Void) {
            id = UIApplication.shared.beginBackgroundTask { MainActor.assumeIsolated { onEnd() } }
        }

        func end() {
            guard id != .invalid else { return }
            UIApplication.shared.endBackgroundTask(id)
            id = .invalid
        }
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
        } catch VideoShrinker.Failure.depth {
            return .failed("iOS only handed over the version without the blur, so nothing was changed.")
        } catch let problem as Problem {
            return wasLeft && problem == .notLoaded ? .waiting : .failed(problem.rawValue)
        } catch {
            if wasLeft { outside.note("stopped with \((error as NSError).domain) \((error as NSError).code)") }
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
        let loaded = try await source(movie, of: asset)
        defer { if let file = loaded.temporary { try? FileManager.default.removeItem(at: file.deletingLastPathComponent()) } }
        let (movie, facts) = (loaded.movie, loaded.facts)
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
        // An edited or cinematic video is kept twice, and both leave with the original.
        let total = await VideoLibrary.parts(of: [asset])[asset.localIdentifier]?.total ?? 0
        return try await finish(job, file: file, name: name, before: max(total, facts.bytes), traits: traits)
    }

    /// What is to be made smaller, and what is known about it.
    private func source(_ movie: AVURLAsset?, of asset: PHAsset) async throws -> (movie: AVURLAsset, facts: VideoFacts, temporary: URL?) {
        do {
            guard let movie else { throw asset.mediaSubtypes.contains(.videoCinematic) ? VideoShrinker.Failure.depth : Problem.notLoaded }
            return (movie, try await VideoShrinker.facts(of: movie, bytes: VideoLibrary.bytes(of: movie.url)), nil)
        } catch VideoShrinker.Failure.depth {
            guard let finished = try await VideoLibrary.finishedMovie(of: asset) else { throw VideoShrinker.Failure.depth }
            do {
                let facts = try await VideoShrinker.facts(of: finished, bytes: VideoLibrary.bytes(of: finished.url))
                return (finished, facts, finished.url)
            } catch {
                try? FileManager.default.removeItem(at: finished.url.deletingLastPathComponent())
                throw error
            }
        }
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
