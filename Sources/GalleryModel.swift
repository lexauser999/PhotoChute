import Combine
import Photos
import SwiftUI

/// Tells the tabs about changes, but not while the deck covers them. Redrawing three hidden
/// screens on every swipe takes time exactly when a card should start to fly.
@MainActor
final class LibraryFeed: ObservableObject {
    var isPaused = false { didSet { if oldValue, !isPaused { objectWillChange.send() } } }
    private var link: AnyCancellable?

    func follow(_ model: GalleryModel) {
        link = model.objectWillChange.sink { [weak self] _ in
            if let self, !self.isPaused { self.objectWillChange.send() }
        }
    }
}

/// The library, every decision, and the deck being reviewed. All screens read from here.
@MainActor
final class GalleryModel: NSObject, ObservableObject {
    enum Phase { case welcome, loading, denied, ready }

    struct MonthSummary: Identifiable {
        let month: Month
        let total: Int
        let cover: PHAsset?
        let newest: PHAsset?
        let newestDate: Date?
        /// How many items were kept or put in the trash.
        let done: Int
        var id: Month { month }
        var isFinished: Bool { total > 0 && done >= total }
        var isStarted: Bool { done > 0 && !isFinished }
    }

    struct DeckExit {
        let token = UUID()
        let scope: Scope
        let id: String
    }

    /// For screens that can be behind the deck.
    let feed = LibraryFeed()
    /// Videos being made smaller, which goes on while everything else is used.
    let shrinks = ShrinkQueue()
    /// Looks for photos that look alike.
    let similar = SimilarFinder()
    /// Where the deck was closed, so that the grid behind it can show that place.
    private(set) var lastExit: DeckExit?
    @Published private(set) var phase = Phase.loading
    @Published private(set) var isLimited = false
    /// Changes whenever the library does, so that screens know when to read it again.
    @Published private(set) var version = 0
    @Published private(set) var albums: [Album] = []
    /// Set while reviewing.
    @Published private(set) var deck: Deck?
    /// Queued items that are still in the library, from every month.
    @Published private(set) var chute: [Item] = []
    @Published private(set) var isEmptying = false
    /// iOS has not answered the delete request for a while.
    @Published private(set) var isDeleteSlow = false
    /// Size of the batch that was just deleted.
    @Published private(set) var lastDeleted = 0
    /// For Insights. Filled in while sizes are being read.
    @Published private(set) var stats: LibraryStats?
    /// How many sizes have been read, or nil when that is finished.
    @Published private(set) var measured: Int?
    private(set) var sizes: [String: Int64] = [:]
    /// Leaves out what was kept before. Someone who wants a second look can turn it off.
    @Published var skipsKept = UserDefaults.standard.bool(forKey: "skipsKept") {
        didSet { UserDefaults.standard.set(skipsKept, forKey: "skipsKept") }
    }
    @Published private var state = ReviewState() { didSet { doneCounts = nil } }
    /// Hearts tapped here that the library hasn't reported back yet.
    @Published private var favourites: [String: Bool] = [:]

    private let store = ReviewStore.standard
    private var contents = PhotoLibrary.Contents() { didSet { doneCounts = nil } }
    /// Worked out when needed, since it means going through the whole library.
    private var doneCounts: [Month: Int]?
    /// Single burst frames in the trash. The library's own list only has the burst as a whole.
    private var frames: [String: Item] = [:]
    private var lastSwipe = Date.distantPast
    /// Items in the delete request iOS is working on. They can't change until it answers.
    private var submitted: Set<String> = []
    private var result: PHFetchResult<PHAsset>?
    private var hasStarted = false
    private var isLoading = false
    private var missedChange = false
    private var generation = 0
    private var reloadTask: Task<Void, Never>?
    private var measuredVersion: Int?
    private var saveTask: Task<Void, Never>?
    private var reviewedTask: Task<Void, Never>?
    private var albumTask: Task<Void, Never>?

    override init() {
        super.init()
        shrinks.model = self
        similar.model = self
    }

    // MARK: Reading

    var items: [Item] { contents.items }
    var deletedCount: Int { state.deletedCount }
    var deletedBytes: Int64 { state.deletedBytes }
    /// Originals that were deleted after a smaller copy was made.
    var shrunk: (count: Int, before: Int64, saved: Int64) { (state.shrunkCount, state.shrunkBefore, state.savedBytes) }
    /// The same for originals that are still in the trash.
    var shrunkWaiting: (count: Int, bytes: Int64) { state.waiting }

    func item(_ id: String?) -> Item? {
        guard let id else { return nil }
        return contents.indexByID[id].map { contents.items[$0] } ?? frames[id]
    }

    func isQueued(_ id: String) -> Bool { state.isQueued(id) }
    func isDone(_ id: String) -> Bool { state.isDone(id) }
    /// How many items one of the clean-up sets has.
    func targetCount(_ scope: Scope) -> Int { contents.targets[scope]?.count ?? 0 }
    func isFavourite(_ item: Item) -> Bool { favourites[item.id] ?? item.info.isFavourite }
    func summary(of category: Category) -> PhotoLibrary.Summary? { contents.categories[category] }

    /// Newest first.
    var months: [MonthSummary] {
        let counts = doneCounts ?? contents.items.reduce(into: [:]) { counts, item in
            if state.isDone(item.id) { counts[item.info.month, default: 0] += 1 }
        }
        doneCounts = counts
        return contents.months.keys.sorted(by: >).map { month in
            let summary = contents.months[month]
            return MonthSummary(month: month, total: summary?.count ?? 0, cover: summary?.cover, newest: summary?.newest,
                newestDate: summary?.dates.first, done: counts[month] ?? 0)
        }
    }

    /// The month someone was last busy with, or else the newest one that was started.
    func startedMonth(in months: [MonthSummary]) -> MonthSummary? {
        let last = UserDefaults.standard.string(forKey: "lastMonth")
        return months.first { $0.month.key == last && $0.isStarted } ?? months.first(where: \.isStarted)
    }

    /// The next older month.
    func month(after month: Month) -> Month? { contents.months.keys.filter { $0 < month }.max() }

    func items(in scope: Scope) -> [Item] {
        switch scope {
        case .all: return items
        case .random:
            // What was decided before doesn't come back, until nothing else is left.
            let open = items.filter { !state.isDone($0.id) }
            return (open.isEmpty ? items : open).shuffled()
        case .longestVideos:
            return items.filter { $0.info.kind == .video }.sorted { $0.info.duration > $1.info.duration }
        case .largest:
            return items.compactMap { item in sizes[item.id].map { (item, $0) } }.sorted { $0.1 > $1.1 }.map(\.0)
        case .recent, .oldScreenshots, .shortVideos: return (contents.targets[scope] ?? []).compactMap { item($0) }
        case .largeVideos:
            return items(in: .largest).filter { $0.info.kind == .video && sizes[$0.id]! >= Target.largeVideo }
        case .similar: return []
        case .year(let year): return items.filter { $0.info.month.year == year }
        case .day(let month, let day):
            return items.filter { $0.info.month == month && $0.info.day == day }.reversed()
        // From the first day of the month to the last.
        case .month(let month): return items.filter { $0.info.month == month }.reversed()
        case .category(let category):
            let today = PhotoLibrary.today()
            return items.filter { category.contains($0.info, today: today) }
        case .album(let id, _): return PhotoLibrary.ids(inAlbum: id).compactMap { item($0) }
        }
    }

    // MARK: Starting

    func start() async {
        guard !hasStarted else { return }
        let status = PHPhotoLibrary.authorizationStatus(for: .readWrite)
        if status == .notDetermined {
            phase = .welcome
        } else {
            await open(status)
        }
    }

    func askForAccess() async {
        await open(await PHPhotoLibrary.requestAuthorization(for: .readWrite))
    }

    private func open(_ status: PHAuthorizationStatus) async {
        guard !hasStarted else { return }
        guard status == .authorized || status == .limited else {
            phase = .denied
            return
        }
        hasStarted = true
        feed.follow(self)
        phase = .loading
        isLimited = status == .limited
        let loaded = store.load()
        state = loaded.state
        PHPhotoLibrary.shared().register(self)
        await load(await PhotoLibrary.fetch())
        if missedChange {
            missedChange = false
            await load(await PhotoLibrary.fetch())
        }
        phase = .ready
        shrinks.restore()
        if loaded.recovered {
            Presenter.alert("Your saved progress couldn't be read, so the review starts from the beginning. No photos were deleted.")
        }
    }

    // MARK: Reviewing

    /// Starts at the beginning of the scope, or at one item. `ids` is for lists that are already on screen.
    func review(_ scope: Scope, ids: [String]? = nil, isReversed: Bool = false, from first: String? = nil) {
        // A list on screen can be a moment older than the library.
        let ids = (ids ?? items(in: scope).map(\.id)).filter { item($0) != nil }
        deck = Deck(scope: scope, ids: ids, isReversed: isReversed, from: first, isSkipped: skip(in: scope, isChosen: first != nil))
        feed.isPaused = true
    }

    /// Continues a month at the first item that is still open.
    func resume(_ month: Month) {
        review(.month(month))
        if let place = resumePoint { jump(to: place.id) }
    }

    /// What swiping passes over: always the trash, and kept items if someone asked for that.
    /// Not when they picked the place themselves, because then they expect its neighbours.
    private func skip(in scope: Scope, isChosen: Bool) -> Deck.Test {
        let state = self.state
        guard skipsKept, !isChosen, scope != .similar else { return state.isQueued }
        return state.isDone
    }

    private var isSkipped: Deck.Test {
        deck.map { skip(in: $0.scope, isChosen: $0.startsAtChoice) } ?? state.isQueued
    }

    /// The first item nobody has decided yet, if that isn't where the deck is now.
    var resumePoint: (id: String, number: Int)? {
        guard let deck, let index = deck.resumePoint(isDone: state.isDone) else { return nil }
        return (deck.ids[index], index + 1)
    }

    /// Also forgets what was kept in here. The trash stays as it is.
    func startOver() {
        guard let deck else { return }
        state.setReviewed(false, deck.ids)
        saveReviewed()
        restart(deck, isReversed: deck.isReversed)
    }

    func reverseDeck() {
        if let deck { restart(deck, isReversed: !deck.isReversed) }
    }

    /// The same items again, also in a random mix.
    private func restart(_ deck: Deck, isReversed: Bool) {
        review(deck.scope, ids: deck.isReversed ? deck.ids.reversed() : deck.ids, isReversed: isReversed)
    }

    /// Turning it on moves on from an item that was already kept.
    func setSkipsKept(_ isOn: Bool) {
        skipsKept = isOn
        if isOn, let deck, let current = deck.current, state.isDone(current) {
            restart(deck, isReversed: deck.isReversed)
        }
    }

    func jump(to id: String) { deck?.jump(to: id) }

    /// The current item of the deck and the next few.
    func upcoming() -> [Item] {
        (deck?.upcoming(5, isSkipped: isSkipped) ?? []).compactMap { item($0) }
    }

    func closeDeck() {
        if let deck, let id = deck.current ?? deck.previous { lastExit = DeckExit(scope: deck.scope, id: id) }
        deck = nil
        feed.isPaused = false
    }

    /// Asked before the card leaves, so that it never flies away for nothing.
    func canDecide(_ decision: Decision, _ item: Item) -> Bool {
        guard deck?.current == item.id else { return false }
        if submitted.contains(item.id) {
            // Taking it out now would only look as if it helped.
            guard decision == .chute else {
                Presenter.alert("This is being deleted right now, so it can't be taken out of the trash.")
                return false
            }
            return true
        }
        return decision == .keep || canDelete(item)
    }

    /// Decides the item on screen. Call `canDecide` first.
    func swipe(_ decision: Decision, _ item: Item) {
        guard deck?.current == item.id else { return }
        lastSwipe = Date()
        decide(decision == .chute, item)
    }

    /// Queues or keeps the current item, remembers how to undo that, and moves on.
    private func decide(_ isQueued: Bool, _ item: Item) {
        guard let deck else { return }
        let wasQueued = state.isQueued(item.id)
        let wasReviewed = state.reviewed.contains(item.id)
        if isQueued, let burst = item.asset.burstIdentifier, item.info.isBurst { state.setPicked(nil, in: burst) }
        setQueued(isQueued, item)
        if !isQueued { state.setReviewed(true, [item.id]) }
        saveReviewed()
        if case .month(let month) = deck.scope { UserDefaults.standard.set(month.key, forKey: "lastMonth") }
        self.deck?.advance(wasQueued: wasQueued, wasReviewed: wasReviewed, isQueued: isQueued, isSkipped: isSkipped)
    }

    /// Items that were passed one by one in the large view count as seen.
    func markSeen(_ ids: Set<String>) {
        let new = ids.filter { !state.isDone($0) }
        guard !new.isEmpty else { return }
        state.setReviewed(true, new)
        saveReviewed()
    }

    /// Steps back to look. The chute stays as it is. Returns the item before that one.
    func goBack() -> Item? {
        deck?.goBack()
        return item(deck?.previous)
    }

    /// Takes back the last decision and returns to its item.
    func undo() -> Item? {
        guard let last = deck?.actions.last, !submitted.contains(last.id), let action = deck?.undo() else { return nil }
        // The trash may have changed since, for instance because a smaller copy was finished. That stays.
        if let item = item(action.id), state.isQueued(action.id) == action.isQueued { setQueued(action.wasQueued, item) }
        state.setReviewed(action.wasReviewed, [action.id])
        saveReviewed()
        return item(deck?.previous)
    }

    /// Changes the chute from outside the swiping. An open deck moves on if its current item was queued.
    /// Returns what really changed, so that it can be taken back.
    @discardableResult
    func setQueued(_ isQueued: Bool, for items: [Item]) -> [String] {
        var changed: [Item] = []
        var refused = 0
        for item in items where !submitted.contains(item.id) && state.isQueued(item.id) != isQueued {
            // One item that iOS protects must not stop the others.
            if isQueued, !item.asset.canPerform(.delete) { refused += 1 } else { changed.append(item) }
        }
        for item in changed {
            if isQueued, deck?.current == item.id {
                decide(true, item)
            } else {
                setQueued(isQueued, item)
                if !isQueued { state.setReviewed(true, [item.id]) }
            }
        }
        saveReviewed()
        if refused > 0 {
            Presenter.alert(refused == 1 && items.count == 1
                ? "iOS doesn't allow this item to be deleted." : "iOS doesn't allow deleting \(itemCount(refused)). The rest was moved.")
        }
        return changed.map(\.id)
    }

    /// Takes back moving several items to the trash. They count as undecided again.
    func takeBack(_ ids: [String]) {
        for item in ids.compactMap({ item($0) }) where !submitted.contains(item.id) { setQueued(false, item) }
    }

    // MARK: Smaller copies

    func hasSmallerCopy(_ id: String) -> Bool { state.smaller[id] != nil }

    /// After a smaller copy was saved. Whoever is looking at the original stays there.
    /// Returns whether the original is in the trash now.
    func addSmaller(_ id: String, before: Int64, after: Int64, copy: String?) -> Bool {
        state.addSmaller(id, before: before, after: after)
        // The copy isn't new to anyone, so it doesn't have to be decided again.
        if let copy { state.setReviewed(true, [copy]) }
        if let item = item(id), item.asset.canPerform(.delete) { setQueued(true, item) }
        // The app may be in the background and closed at any moment.
        saveNow()
        return state.isQueued(id)
    }

    // MARK: Similar photos and bursts

    func isNotSimilar(_ ids: [String]) -> Bool { state.isNotSimilar(ids) }

    func setNotSimilar(_ isApart: Bool, _ ids: [String]) {
        if isApart { state.setNotSimilar(ids) } else { state.takeBackNotSimilar(ids) }
        save()
    }

    func pickedFrames(in burst: String?) -> [String]? { burst.flatMap { state.pickedFrames[$0] } }

    /// Keeps these frames of a burst and puts the others in the trash, one by one.
    func pick(_ kept: Set<String>, from all: [PHAsset], in burst: String) {
        let calendar = Calendar(identifier: .gregorian)
        state.setPicked(all.map(\.localIdentifier).filter(kept.contains), in: burst)
        let current = deck?.current
        let wasDone = current.map { (state.isQueued($0), state.reviewed.contains($0)) }
        for asset in all where !submitted.contains(asset.localIdentifier) {
            let item = Item(asset, calendar: calendar)
            let isKept = kept.contains(item.id)
            if contents.indexByID[item.id] == nil { frames[item.id] = isKept ? nil : item }
            setQueued(!isKept && asset.canPerform(.delete), item)
            if isKept { state.setReviewed(true, [item.id]) }
        }
        saveReviewed()
        // The burst on screen is decided now.
        if let current, let wasDone, all.contains(where: { $0.localIdentifier == current }) {
            deck?.advance(wasQueued: wasDone.0, wasReviewed: wasDone.1, isQueued: state.isQueued(current), isSkipped: isSkipped)
        }
    }

    /// The trash with everything that goes with it.
    func withHiddenFrames(_ items: [Item]) async -> [PHAsset] {
        await PhotoLibrary.withHiddenFrames(items.map(\.asset), picked: state.pickedFrames)
    }

    private func canDelete(_ item: Item) -> Bool {
        if item.asset.canPerform(.delete) { return true }
        Presenter.alert("iOS doesn't allow this item to be deleted.")
        return false
    }

    private func setQueued(_ isQueued: Bool, _ item: Item) {
        guard state.isQueued(item.id) != isQueued else { return }
        state.setQueued(isQueued, item.id)
        if isQueued { chute.append(item) } else { chute.removeAll { $0.id == item.id } }
        lastDeleted = 0
        save()
    }

    // MARK: Favourites

    func setFavourite(_ isFavourite: Bool, for items: [Item]) {
        let ids = items.map(\.id)
        for id in ids { favourites[id] = isFavourite }
        Task {
            do {
                try await PhotoLibrary.setFavourite(isFavourite, ids)
            } catch {
                for id in ids { favourites[id] = nil }
                if (error as? PHPhotosError)?.code != .userCancelled {
                    Presenter.alert("The favourite couldn't be changed. \(error.localizedDescription)")
                }
            }
        }
    }

    // MARK: Emptying the chute

    func emptyChute() async {
        guard !isEmptying, !chute.isEmpty else { return }
        // One item that can't be deleted would make the whole batch fail.
        let busy = chute.filter { shrinks.isBusy($0.id) }.count
        let batch = chute.filter { $0.asset.canPerform(.delete) && !shrinks.isBusy($0.id) }
        let blocked = chute.count - batch.count - busy
        guard !batch.isEmpty else {
            return Presenter.alert(busy > 0
                ? "This is still being made smaller. Try again when that is finished."
                : "iOS doesn't allow these items to be deleted.")
        }

        isEmptying = true
        submitted = Set(batch.map(\.id))
        saveNow()
        // Without this, a request that iOS never answers would lock the chute.
        let slowTimer = Task {
            try await Task.sleep(nanoseconds: 15_000_000_000)
            isDeleteSlow = true
        }
        defer {
            slowTimer.cancel()
            isDeleteSlow = false
            isEmptying = false
            submitted = []
        }

        let assets = await withHiddenFrames(batch).filter { $0.canPerform(.delete) }
        let ids = Array(Set(assets.map(\.localIdentifier)))
        let sizes = await SizeIndex.shared.sizes(of: assets)
        do {
            try await PhotoLibrary.delete(ids)
        } catch {
            // The chute stays as it was.
            if (error as? PHPhotosError)?.code != .userCancelled {
                Presenter.alert("Nothing was deleted. \(error.localizedDescription)")
            }
            return
        }

        state.markDeleted(ids, sizes: sizes)
        saveNow()
        chute.removeAll { submitted.contains($0.id) }
        for id in ids { frames[id] = nil }
        lastDeleted = ids.count
        Haptics.success()
        await load(await PhotoLibrary.fetch())
        if busy > 0 {
            Presenter.alert("\(itemCount(busy)) left in the trash, still being made smaller.")
        } else if blocked > 0 {
            Presenter.alert("\(itemCount(blocked)) left in the trash because iOS doesn't allow deleting them.")
        }
    }

    // MARK: Library

    private func load(_ newResult: PHFetchResult<PHAsset>) async {
        generation += 1
        let current = generation
        result = newResult
        isLoading = true
        let loaded = await PhotoLibrary.contents(of: newResult)
        let extra = await PhotoLibrary.items(state.chute.filter { loaded.indexByID[$0] == nil })
        guard current == generation else { return }
        isLoading = false
        contents = loaded
        frames = Dictionary(extra.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        favourites = [:]
        adoptOldPlaces()
        chute = state.chute.compactMap { item($0) }
        deck?.keepOnly({ item($0) != nil }, isSkipped: isSkipped)
        version += 1
        loadAlbums()
    }

    /// Versions before 1.6 remembered a date for each month instead of the items.
    private func adoptOldPlaces() {
        guard !state.places.isEmpty else { return }
        let started = Dictionary(grouping: contents.items.filter { state.places[$0.info.month.key] != nil }, by: \.info.month)
        guard !started.isEmpty else { return }
        for (month, items) in started { state.adopt(month, items.map { ($0.id, $0.info.date) }) }
        saveNow()
    }

    private func loadAlbums() {
        albumTask?.cancel()
        albumTask = Task {
            // Adding to albums one by one would otherwise read all of them each time.
            if !albums.isEmpty { try? await Task.sleep(nanoseconds: 500_000_000) }
            guard !Task.isCancelled else { return }
            let found = await PhotoLibrary.albums()
            if !Task.isCancelled { albums = found }
        }
    }

    private func libraryChanged(_ change: PHChange) async {
        guard let result else {
            missedChange = true
            return
        }
        guard let details = change.changeDetails(for: result) else {
            loadAlbums()
            return
        }
        self.result = details.fetchResultAfterChanges
        // What was deleted in the Photos app leaves the trash too, so it doesn't come back with a recovered photo.
        // With limited access, leaving the list only means that it isn't shared with the app any more.
        let removed = isLimited ? [] : details.removedObjects.map(\.localIdentifier).filter { !submitted.contains($0) }
        if !removed.isEmpty {
            state.forget(removed)
            saveReviewed()
        }
        // Hearts and edits change items in place. Anything else is read again.
        let onlyEdits = details.hasIncrementalChanges && !details.hasMoves && !isLoading && reloadTask == nil
            && (details.insertedIndexes?.isEmpty ?? true) && (details.removedIndexes?.isEmpty ?? true)
        if onlyEdits, replace(details.changedObjects) {
            version += 1
            // Putting a photo into an album also arrives here, as a change to the photo.
            loadAlbums()
        } else {
            reloadSoon()
        }
    }

    /// Changes often come in bursts, and reading everything again must not get in the way of a swipe.
    private func reloadSoon() {
        guard reloadTask == nil else { return }
        reloadTask = Task {
            for _ in 0..<20 {
                try? await Task.sleep(nanoseconds: 200_000_000)
                if Date().timeIntervalSince(lastSwipe) > 0.5 { break }
            }
            reloadTask = nil
            if let result = self.result { await load(result) }
        }
    }

    private func replace(_ assets: [PHAsset]) -> Bool {
        let calendar = Calendar(identifier: .gregorian)
        let new = assets.map { Item($0, calendar: calendar) }
        // A new date moves the item to another place, and a new heart changes the Favourites count.
        for item in new {
            guard let old = self.item(item.id), old.info.date == item.info.date else { return false }
        }
        for item in new {
            guard let index = contents.indexByID[item.id] else { continue }
            let change = (item.info.isFavourite ? 1 : 0) - (contents.items[index].info.isFavourite ? 1 : 0)
            if change != 0 {
                var summary = contents.categories[.favourites] ?? PhotoLibrary.Summary()
                summary.count += change
                if summary.cover == nil || summary.count == 1 { summary.cover = item.asset }
                contents.categories[.favourites] = summary.count > 0 ? summary : nil
            }
            contents.items[index] = item
            favourites[item.id] = nil
            if let place = chute.firstIndex(where: { $0.id == item.id }) { chute[place] = item }
        }
        return true
    }

    // MARK: Measuring

    /// Counts appear at once. Sizes take longer and fill in as they are read.
    func measure() async {
        let current = version
        // Coming back to a library that hasn't changed needs no work.
        guard measuredVersion != current else { return }
        let infos = items.map(\.info)
        // The longest videos hold the most, so they are measured first.
        let assets = items.sorted { $0.info.duration > $1.info.duration }.map(\.asset)
        if stats == nil { stats = await Self.stats(infos, sizes) }
        measured = 0
        let busy = Busy()
        let found = await SizeIndex.shared.sizes(of: assets) { done, sizes in
            // One at a time and not too often. Adding everything up again takes longer than reading.
            guard busy.begin() else { return }
            Task {
                let partial = await Self.stats(infos, sizes)
                await MainActor.run {
                    busy.end()
                    guard self.measured != nil, self.version == current else { return }
                    self.stats = partial
                    self.measured = done
                }
            }
        }
        guard !Task.isCancelled else { return }
        sizes = found
        stats = await Self.stats(infos, found)
        measured = nil
        measuredVersion = current
    }

    private final class Busy: @unchecked Sendable {
        private let lock = NSLock()
        private var isBusy = false
        private var last = Date.distantPast

        func begin() -> Bool {
            lock.withLock {
                guard !isBusy, Date().timeIntervalSince(last) > 0.7 else { return false }
                isBusy = true
                return true
            }
        }

        func end() {
            lock.withLock {
                isBusy = false
                last = Date()
            }
        }
    }

    nonisolated private static func stats(
        _ infos: [MediaInfo], _ sizes: [String: Int64]
    ) async -> LibraryStats {
        LibraryStats(infos, sizes: sizes)
    }

    // MARK: Saving

    /// Waits for a short pause, so that fast swiping never competes with writing.
    private func save() {
        saveTask?.cancel()
        saveTask = Task {
            try? await Task.sleep(nanoseconds: 300_000_000)
            if !Task.isCancelled { await write(withReviewed: false) }
        }
    }

    /// The list of kept items can be long, so it is written less often. Leaving the app writes it at once.
    private func saveReviewed() {
        save()
        reviewedTask?.cancel()
        reviewedTask = Task {
            try? await Task.sleep(nanoseconds: 2_000_000_000)
            if !Task.isCancelled { await write(withReviewed: true) }
        }
    }

    nonisolated private static let saveQueue = DispatchQueue(label: "review-save")

    /// One queue for every write, joined from the main actor, so an older file can never replace a newer one.
    private func write(withReviewed: Bool) async {
        let (snapshot, store) = (state, store)
        let result: Result<Void, Error> = await withCheckedContinuation { done in
            Self.saveQueue.async { done.resume(returning: Result { try store.save(snapshot, withReviewed: withReviewed) }) }
        }
        if case .failure(let error) = result {
            Presenter.alert("Progress couldn't be saved. \(error.localizedDescription)")
        }
    }

    /// For moments when the app may be closed next.
    func saveNow() {
        guard hasStarted else { return }
        saveTask?.cancel()
        reviewedTask?.cancel()
        let snapshot = state
        Self.saveQueue.sync { try? store.save(snapshot) }
    }
}

extension GalleryModel: PHPhotoLibraryChangeObserver {
    nonisolated func photoLibraryDidChange(_ changeInstance: PHChange) {
        Task { @MainActor in await self.libraryChanged(changeInstance) }
    }
}
