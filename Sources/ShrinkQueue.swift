import AVFoundation
import Combine
import Photos
import SwiftUI

/// One video or Live Photo on its way to becoming smaller.
struct ShrinkJob: Identifiable {
    enum Phase: Equatable {
        case waiting
        case loading(Double?)
        /// Trying short pieces, to find out how far it can go.
        case checking(Double)
        case working(Double)
        /// Looking at the finished copy next to the original.
        case comparing
        case saving
        /// `copy` is the new item. The original can be missing from the trash if iOS doesn't allow deleting it.
        case done(before: Int64, after: Int64, copy: String?, isQueued: Bool)
        /// Nothing was changed, for a good reason.
        case left(String)
        case failed(String)
    }

    let id = UUID()
    let item: Item
    let work: ShrinkWork
    /// The smaller copy that this one is to take the place of.
    var replaces: String?
    var phase = Phase.waiting

    var isOver: Bool {
        switch phase {
        case .done, .left, .failed: return true
        default: return false
        }
    }

    var isFailed: Bool { if case .failed = phase { return true } else { return false } }

    /// Once the copy is being saved, iOS can't be stopped any more.
    var canStop: Bool { !isOver && phase != .saving }

    /// Loading and encoding take most of the time.
    var progress: Double {
        switch phase {
        case .waiting: return 0
        case .loading(let value): return 0.2 * (value ?? 0)
        case .checking(let value): return 0.2 + 0.1 * value
        case .working(let value): return 0.3 + 0.6 * value
        case .comparing: return 0.92
        case .saving: return 0.96
        case .done, .left, .failed: return 1
        }
    }

    /// How much there is to do, in seconds of ordinary 1080p video.
    var size: Double {
        guard work != .still else { return 1 }
        return max(1, item.info.duration * Double(item.asset.pixelWidth * item.asset.pixelHeight) / (1920 * 1080))
    }
}

/// Makes items smaller one after another, while the rest of the app stays usable.
@MainActor
final class ShrinkQueue: ObservableObject {
    @Published private(set) var jobs: [ShrinkJob] = [] { didSet { remember() } }
    /// The next one waits until the iPhone has cooled down.
    @Published private(set) var isTooHot = false
    /// Everything that is left needs more space than there is.
    @Published private(set) var isFull = false

    /// Says once what became of everything that was started.
    let finished = PassthroughSubject<String, Never>()

    /// Set by the model that owns this.
    weak var model: GalleryModel?
    private var current: (id: UUID, task: Task<Void, Never>)?
    /// What was started since the queue was last empty.
    private var batch: Set<UUID> = []
    /// These didn't fit. They wait until there may be more space.
    private var tooLarge: Set<UUID> = []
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
                if self.isRunning, !self.isFull { self.outside.begin(text: self.summary) }
                // Someone may have made room in Photos.
                self.goOn()
            }
        }
        outside.onStop = { [weak self] in
            guard let self else { return }
            self.hasStoppedOutside = true
            if UIApplication.shared.applicationState == .background { self.current?.task.cancel() }
        }
        center.addObserver(forName: ProcessInfo.thermalStateDidChangeNotification, object: nil, queue: .main) { [weak self] _ in
            Task { @MainActor [weak self] in self?.next() }
        }
    }

    // MARK: Surviving a restart

    private struct Saved: Codable, Equatable {
        let item: String
        let work: ShrinkWork
        var replaces: String?
        /// What went wrong. It stays in the list until someone has dealt with it.
        var problem: String?
    }

    private static let savedKey = "shrinkJobs"
    private static let startsKey = "shrinkStarts"
    private var saved: [Saved] = []

    private func remember() {
        outside.show(progress, text: summary)
        let open = jobs.compactMap { job -> Saved? in
            if case .failed(let text) = job.phase { return Saved(item: job.item.id, work: job.work, replaces: job.replaces, problem: text) }
            return job.isOver ? nil : Saved(item: job.item.id, work: job.work, replaces: job.replaces)
        }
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
        let work: ShrinkWork
        var replaces: String?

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
        #if DEBUG
        if let model, CommandLine.arguments.contains("-manyJobs") {
            let videos = model.items.filter { $0.info.kind == .video }
            if !videos.isEmpty { add((0..<200).map { ShrinkJob(item: videos[$0 % videos.count], work: .video(.smaller, nil)) }) }
        }
        #endif
        if let left = Checkpoint.left {
            // The copy was saved, but the app ended before it took note. Making it again would leave two.
            if let model, let item = model.item(left.item), model.item(left.copy) != nil, !hasCopy(left.item, besides: left.replaces) {
                let isQueued = await model.addSmaller(
                    left.item, before: left.before, after: left.after, copy: left.copy, replacing: left.replaces)
                await VideoLibrary.copyNotes(from: left.item, to: left.copy)
                jobs.append(ShrinkJob(item: item, work: left.work, replaces: left.replaces, phase: .done(
                    before: left.before, after: left.after, copy: left.copy, isQueued: isQueued)))
            }
            Checkpoint.clear()
        }
        guard let model, !isRunning, let data = defaults.data(forKey: Self.savedKey),
              let all = try? JSONDecoder().decode([Saved].self, from: data), !all.isEmpty else { return }
        for entry in all {
            guard let problem = entry.problem, let item = model.item(entry.item), !hasCopy(entry.item, besides: entry.replaces) else { continue }
            jobs.append(ShrinkJob(item: item, work: entry.work, replaces: entry.replaces, phase: .failed(problem)))
        }
        var open = all.filter { $0.problem == nil }
        guard !open.isEmpty else { return }
        // If the first one never gets through, it may be what ends the app. It must not do that forever.
        let starts = defaults.integer(forKey: Self.startsKey) + 1
        if starts > 3 {
            let first = open.removeFirst()
            if let item = model.item(first.item), !hasCopy(first.item, besides: first.replaces) {
                jobs.append(ShrinkJob(item: item, work: first.work, replaces: first.replaces, phase: .failed(
                    "PhotoChute was closed several times while it worked on this, so it was left out. You can start it again.")))
            }
        }
        defaults.set(starts > 3 ? 0 : starts, forKey: Self.startsKey)
        let left = open.filter { !hasCopy($0.item, besides: $0.replaces) }
        add(left.compactMap { entry in model.item(entry.item).map { ShrinkJob(item: $0, work: entry.work, replaces: entry.replaces) } })
    }

    private func hasCopy(_ item: String, besides old: String?) -> Bool {
        guard let copy = model?.smallerCopy(of: item) else { return false }
        return copy != old
    }

    // MARK: What is going on

    var isRunning: Bool { jobs.contains { !$0.isOver } }

    /// Only what belongs together. Something that failed yesterday is no part of today's progress.
    private var shown: [ShrinkJob] { jobs.filter { batch.contains($0.id) } }

    /// For the Lock Screen.
    private var summary: String {
        let shown = self.shown
        let done = shown.filter(\.isOver).count
        return shown.count == 1 ? shown[0].item.moment : "\(min(done + 1, shown.count).formatted()) of \(shown.count.formatted())"
    }

    var progress: Double {
        let (done, all) = shown.reduce((0.0, 0.0)) { ($0.0 + $1.progress * $1.size, $0.1 + $1.size) }
        return all > 0 ? done / all : 0
    }

    /// Nil until it can be told from what has been done.
    var secondsLeft: Double? {
        guard isRunning, !isFull, !isTooHot else { return nil }
        let left = shown.filter { !$0.isOver }.reduce(0.0) { $0 + (1 - $1.progress) * $1.size }
        if let pace { return left / pace }
        guard let start = started, let job = jobs.first(where: { $0.id == current?.id }), case .working(let share) = job.phase, share > 0.15 else { return nil }
        return left * Date().timeIntervalSince(start) / (job.size * (job.progress - 0.2))
    }

    /// How much gets done each second, learned from what was finished on this iPhone.
    private var pace: Double? = {
        let value = UserDefaults.standard.double(forKey: "shrinkPace")
        return value > 0 ? value : nil
    }()
    /// When the current one was there and the work on it began.
    private var started: Date?

    private func learn(from job: ShrinkJob) {
        guard let started, job.work != .still, !wasLeft else { return }
        let new = 0.8 * job.size / max(1, Date().timeIntervalSince(started))
        pace = pace.map { ($0 + new) / 2 } ?? new
        UserDefaults.standard.set(pace, forKey: "shrinkPace")
    }

    /// Its file is still being read, so it can't be deleted yet.
    func isBusy(_ item: String) -> Bool { jobs.contains { $0.item.id == item && !$0.isOver } }

    // MARK: Starting and stopping

    func add(_ items: [Item], _ work: ShrinkWork, replaces: (Item) -> String? = { _ in nil }) {
        add(items.map { ShrinkJob(item: $0, work: work, replaces: replaces($0)) })
    }

    private func add(_ new: [ShrinkJob]) {
        if !isRunning { batch = [] }
        let busy = Set(jobs.filter { !$0.isOver }.map(\.item.id))
        let new = new.filter { !busy.contains($0.item.id) }
        guard !new.isEmpty else { return }
        batch.formUnion(new.map(\.id))
        let again = Set(new.map(\.item.id))
        jobs = jobs.filter { !again.contains($0.item.id) } + new
        // Only something someone just started may go on after the app was left.
        outside.begin(text: summary)
        next()
    }

    /// Once more, after something went wrong.
    func retry(_ job: ShrinkJob) {
        guard let item = model?.item(job.item.id) else { return dismiss(job.id) }
        add([ShrinkJob(item: item, work: job.work, replaces: job.replaces)])
    }

    func retryAll() {
        let failed = jobs.filter(\.isFailed)
        let gone = Set(failed.filter { model?.item($0.item.id) == nil }.map(\.id))
        if !gone.isEmpty { jobs.removeAll { gone.contains($0.id) } }
        add(failed.compactMap { job in
            model?.item(job.item.id).map { ShrinkJob(item: $0, work: job.work, replaces: job.replaces) }
        })
    }

    func dismiss(_ id: UUID) { jobs.removeAll { $0.id == id && $0.isOver } }

    func stop(_ id: UUID) { stop { $0.id == id } }

    /// What is being saved right now can't be stopped any more.
    func stopAll() { stop { _ in true } }

    private func stop(_ isMeant: (ShrinkJob) -> Bool) {
        let gone = Set(jobs.filter { $0.canStop && isMeant($0) }.map(\.id))
        guard !gone.isEmpty else { return }
        jobs.removeAll { gone.contains($0.id) }
        tooLarge.subtract(gone)
        if let current, gone.contains(current.id) { current.task.cancel() } else { next() }
    }

    /// Once everything is over and someone has seen it. What went wrong stays until it is dealt with.
    func clearFinished() {
        guard !isRunning else { return }
        jobs.removeAll { $0.isOver && !$0.isFailed }
    }

    /// There may be more space now.
    func goOn() {
        tooLarge = []
        next()
    }

    private func next() {
        guard current == nil else { return }
        let state = ProcessInfo.processInfo.thermalState
        let isHot = state == .serious || state == .critical
        let isWaiting = jobs.contains { $0.phase == .waiting }
        let job = jobs.first { $0.phase == .waiting && !tooLarge.contains($0.id) }
        isTooHot = isHot && job != nil
        if isFull != (job == nil && isWaiting) {
            isFull.toggle()
            if isFull { finished.send("This iPhone is full. Empty the trash to go on.") }
        }
        if job == nil { outside.end(isDone: !isWaiting) }
        if !isWaiting { tellResult() }
        let mayRun = UIApplication.shared.applicationState != .background || (outside.isActive && !hasStoppedOutside)
        guard mayRun, !isHot, let job else {
            UIApplication.shared.isIdleTimerDisabled = false
            return
        }
        // The screen going dark would stop the work.
        UIApplication.shared.isIdleTimerDisabled = true
        wasLeft = UIApplication.shared.applicationState == .background
        started = nil
        let hold = Hold()
        hold.begin { [weak self] in
            // With the newer way of going on, this short one isn't needed any more.
            if self?.outside.isActive == true { return hold.end() }
            self?.wasLeft = true
            self?.current?.task.cancel()
        }
        // Swiping comes first.
        current = (job.id, Task(priority: Patience.isInHurry ? .userInitiated : .utility) {
            let result = await run(job)
            if case .waiting = result, UIApplication.shared.applicationState == .background {
                hasStoppedOutside = true
                outside.end(isDone: false)
            }
            if case .done = result { learn(from: job) }
            set(result, for: job.id)
            current = nil
            hold.end()
            UserDefaults.standard.removeObject(forKey: Self.startsKey)
            next()
        })
    }

    /// One message for everything, not one for each of two hundred.
    private func tellResult() {
        let over = shown.filter(\.isOver)
        batch = []
        guard !over.isEmpty else { return }
        var (count, before, after, isQueued, left, failed) = (0, Int64(0), Int64(0), true, [String](), 0)
        for job in over {
            switch job.phase {
            case .done(let was, let now, _, let isInTrash):
                count += 1
                before += was
                after += now
                isQueued = isQueued && isInTrash
            case .left(let reason): left.append(reason)
            default: failed += 1
            }
        }
        var parts: [String] = []
        if count == 1, over.count == 1 {
            parts.append("\(sizeText(before)) is now \(sizeText(after)).")
        } else if count > 0 {
            parts.append("\(count.formatted()) made smaller, \(sizeText(before - after)) saved.")
        }
        if count > 0, isQueued { parts.append(count == 1 ? "The original is in the trash." : "The originals are in the trash.") }
        if over.count == 1, let reason = left.first {
            parts.append(reason)
        } else if !left.isEmpty {
            parts.append("\(left.count.formatted()) left as \(left.count == 1 ? "it is" : "they are").")
        }
        if failed > 0 { parts.append(over.count == 1 ? "It couldn't be made smaller." : "\(failed.formatted()) didn't work.") }
        if count > 0 { Haptics.success() }
        finished.send(parts.joined(separator: " "))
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

    /// For news about the progress, which can arrive when the next step has begun already.
    private func show(_ phase: ShrinkJob.Phase, for id: UUID) {
        guard let old = jobs.first(where: { $0.id == id })?.phase else { return }
        switch (old, phase) {
        case (.loading, .loading), (.checking, .checking), (.working, .working), (.working, .comparing), (.comparing, .working): set(phase, for: id)
        default: break
        }
    }

    // MARK: The work

    private enum Problem: Error { case noSpace, unknownType, changed, onlyAlone(Set<VideoFacts.Loss>), notLarger }

    private func run(_ job: ShrinkJob) async -> ShrinkJob.Phase {
        set(.loading(nil), for: job.id)
        do {
            switch job.work {
            case .video(let goal, let choice): return try await shrink(job, goal, choice)
            case .visible: return try await keepVisible(job)
            case .still: return try await makeStill(job)
            }
        } catch {
            if Task.isCancelled { return wasLeft ? .waiting : .failed("It was stopped, and nothing was changed.") }
            if VideoLibrary.isFull(error) || isNoSpace(error) {
                tooLarge.insert(job.id)
                return .waiting
            }
            if case VideoShrinker.Failure.worse(let promised, let found) = error {
                outside.note(String(format: "copy looked worse, %.3f instead of %.3f", found, promised))
            }
            if let text = Self.reasonToLeave(error) { return .left(text) }
            if wasLeft {
                // iOS takes away the encoder and the connection, so it starts again later.
                outside.note("stopped with \((error as NSError).domain) \((error as NSError).code)")
                return .waiting
            }
            return .failed(Self.explain(error))
        }
    }

    private func isNoSpace(_ error: Error) -> Bool { if case Problem.noSpace = error { return true } else { return false } }

    /// Nothing went wrong. It is better not to touch these.
    private static func reasonToLeave(_ error: Error) -> String? {
        switch error {
        case VideoShrinker.Failure.notSmaller: return "Already compact. Hardly anything would be saved."
        case VideoShrinker.Failure.visible: return "Already compact. Making it smaller would show."
        case VideoShrinker.Failure.worse: return "The finished copy looked worse than promised, so it was thrown away."
        case VideoShrinker.Failure.stereo: return "Spatial videos would lose their depth."
        case VideoShrinker.Failure.log: return "Log videos are made for editing."
        case Problem.notLarger: return "This video isn't larger than 1080p."
        case Problem.onlyAlone(let losses):
            return losses.contains(.proRes)
                ? "This is a ProRes video for editing. Open it by itself to decide."
                : "It has subtitles or chapters that would be lost. Open it by itself to decide."
        default: return nil
        }
    }

    private static func explain(_ error: Error) -> String {
        switch error {
        case VideoShrinker.Failure.depth: return "iOS only handed over the version without the blur, so nothing was changed."
        case VideoShrinker.Failure.noPicture: return "There is no picture in this file, so nothing was changed."
        case VideoShrinker.Failure.incomplete: return "The copy wasn't complete, so it was thrown away. You can try again."
        case Problem.unknownType: return "This kind of file can't be made smaller without changing its type."
        case Problem.changed: return "The original was changed in the meantime, so nothing was replaced. You can start again."
        default: return "Nothing was changed. \(plainText(error))"
        }
    }

    private func shrink(_ job: ShrinkJob, _ goal: Goal, _ known: ShrinkCheck.Choice?) async throws -> ShrinkJob.Phase {
        let asset = job.item.asset
        guard VideoLibrary.canShrink(asset) else { throw VideoShrinker.Failure.stereo }
        let traits = await VideoLibrary.traits(of: asset.localIdentifier)
        let parts = await VideoLibrary.parts(of: [asset])[asset.localIdentifier]
        // Better now than after a long download.
        if let parts {
            let usual = ShrinkPlan.usual(goal, for: VideoLibrary.roughFacts(asset, parts, rate: nil))
            guard await VideoLibrary.hasSpace(for: usual?.bytes ?? (parts.shown ?? parts.total) / 2) else { throw Problem.noSpace }
        }
        let movie = try await VideoLibrary.movie(of: asset, allowDownload: true) { value in
            DispatchQueue.main.async { [weak self] in self?.show(.loading(value), for: job.id) }
        }
        try Task.checkCancellation()
        let loaded = try await VideoLibrary.source(movie, of: asset)
        defer { loaded.clear() }
        let facts = loaded.facts
        started = Date()

        var choice = known
        if choice == nil {
            // Nobody was told what would be lost, so it isn't done.
            guard facts.losses.isEmpty else { throw Problem.onlyAlone(facts.losses) }
            choice = model?.videos.check(of: job.item)?.choices.first { $0.goal == goal }
        }
        if choice == nil {
            guard ShrinkPlan(goal, base: 3, facts: facts) != nil else { throw goal == .hd ? Problem.notLarger : VideoShrinker.Failure.noPicture }
            set(.checking(0), for: job.id)
            let folder = try VideoLibrary.temporaryFolder()
            defer { try? FileManager.default.removeItem(at: folder) }
            let trial = try await VideoTrial.run(loaded.movie, facts: facts, goals: [goal], in: folder) { value in
                DispatchQueue.main.async { [weak self] in self?.show(.checking(value), for: job.id) }
            }
            choice = trial.check.choices.first
            // If this one could be seen, a better one would hardly save anything.
            if choice == nil, goal == .smaller { model?.videos.setCheck(trial.check, for: job.item) }
        }
        guard let choice else { throw VideoShrinker.Failure.visible }
        guard let plan = ShrinkPlan(
            goal, base: choice.base, quality: choice.quality, facts: facts, rate: choice.rate, score: choice.score),
              plan.isWorthIt(for: facts) else { throw VideoShrinker.Failure.notSmaller }

        let name = await Aside.run { VideoLibrary.name(of: asset) }
        guard let type = VideoLibrary.type(of: name) else { throw Problem.unknownType }
        guard await VideoLibrary.hasSpace(for: plan.bytes) else { throw Problem.noSpace }
        let file = try VideoLibrary.temporaryFile(name)
        defer { try? FileManager.default.removeItem(at: file.deletingLastPathComponent()) }
        set(.working(0), for: job.id)
        try await VideoShrinker.make(loaded.movie, facts: facts, plan: plan, to: file, type: type, date: asset.creationDate) { step in
            DispatchQueue.main.async { [weak self] in
                switch step {
                case .working(let value): self?.show(.working(value), for: job.id)
                case .comparing: self?.show(.comparing, for: job.id)
                }
            }
        }
        // An edited or cinematic video is kept twice, and both leave with the original.
        return try await finish(job, file: file, name: name, before: max(parts?.total ?? 0, facts.bytes), traits: traits)
    }

    /// The finished version is copied as it is, so it loses nothing but what an edit left over.
    private func keepVisible(_ job: ShrinkJob) async throws -> ShrinkJob.Phase {
        let asset = job.item.asset
        let traits = await VideoLibrary.traits(of: asset.localIdentifier)
        guard let parts = await VideoLibrary.parts(of: [asset])[asset.localIdentifier], let shown = parts.shown,
              Double(shown) <= (1 - ShrinkPlan.leastSaving) * Double(parts.total) else { throw VideoShrinker.Failure.notSmaller }
        guard await VideoLibrary.hasSpace(for: shown) else { throw Problem.noSpace }
        guard let movie = try await VideoLibrary.finishedMovie(of: asset) else { throw VideoLibrary.NotLoaded() }
        defer { try? FileManager.default.removeItem(at: movie.url.deletingLastPathComponent()) }
        started = Date()
        set(.comparing, for: job.id)
        try await VideoShrinker.verify(movie, seconds: asset.duration)
        if let date = asset.creationDate { try? MovieDates.set(date, in: movie.url) }
        let old = await Aside.run { VideoLibrary.name(of: asset) }
        let name = ((old as NSString).deletingPathExtension as NSString).appendingPathExtension(movie.url.pathExtension) ?? old
        return try await finish(job, file: movie.url, name: name, before: parts.total, traits: traits)
    }

    /// The photo itself is copied as it is, so it loses nothing but the movement and the sound.
    private func makeStill(_ job: ShrinkJob) async throws -> ShrinkJob.Phase {
        let asset = job.item.asset
        let traits = await VideoLibrary.traits(of: asset.localIdentifier)
        guard let before = await SizeIndex.shared.sizes(of: [asset])[asset.localIdentifier] else { throw VideoLibrary.NotLoaded() }
        guard await VideoLibrary.hasSpace(for: before) else { throw Problem.noSpace }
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
        let checkpoint = Checkpoint(item: asset.localIdentifier, before: before, after: after, work: job.work, replaces: job.replaces)
        // After an error there is no copy, so there is nothing to remember.
        defer { Checkpoint.clear() }
        let copy = try await VideoLibrary.save(
            file, as: job.work == .still ? .photo : .video, named: name, like: asset, isFavourite: isFavourite
        ) { id in
            var checkpoint = checkpoint
            checkpoint.copy = id
            checkpoint.store()
        }
        Patience.endAfterSaving()
        let isQueued = await model?.addSmaller(
            asset.localIdentifier, before: before, after: after, copy: copy, replacing: job.replaces) ?? false
        if let copy { await VideoLibrary.copyNotes(from: asset.localIdentifier, to: copy) }
        return .done(before: before, after: after, copy: copy, isQueued: isQueued)
    }
}
