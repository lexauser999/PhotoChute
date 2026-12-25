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
        /// How many items lie before the place reached. Zero if the month wasn't started.
        let reached: Int
        var id: Month { month }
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
    @Published private var state = ReviewState()
    /// Hearts tapped here that the library hasn't reported back yet.
    @Published private var favourites: [String: Bool] = [:]

    private let store = ReviewStore.standard
    private var contents = PhotoLibrary.Contents()
    /// Items in the delete request iOS is working on. They can't change until it answers.
    private var submitted: Set<String> = []
    private var result: PHFetchResult<PHAsset>?
    private var hasStarted = false
    private var isLoading = false
    private var missedChange = false
    private var generation = 0
    private var saveTask: Task<Void, Never>?
    private var albumTask: Task<Void, Never>?

    override init() {
        super.init()
        shrinks.model = self
    }

    // MARK: Reading

    var items: [Item] { contents.items }
    var deletedCount: Int { state.deletedCount }
    var deletedBytes: Int64 { state.deletedBytes }

    func item(_ id: String?) -> Item? {
        id.flatMap { contents.indexByID[$0] }.map { contents.items[$0] }
    }

    func isQueued(_ id: String) -> Bool { state.isQueued(id) }
    /// How many items one of the clean-up sets has.
    func targetCount(_ scope: Scope) -> Int { contents.targets[scope]?.count ?? 0 }
    func isFavourite(_ item: Item) -> Bool { favourites[item.id] ?? item.info.isFavourite }
    func summary(of category: Category) -> PhotoLibrary.Summary? { contents.categories[category] }

    /// Newest first.
    var months: [MonthSummary] {
        contents.months.keys.sorted(by: >).map { month in
            let summary = contents.months[month]
            return MonthSummary(month: month, total: summary?.count ?? 0, cover: summary?.cover, newest: summary?.newest,
                newestDate: summary?.dates.first, reached: reached(in: month))
        }
    }

    private func reached(in month: Month) -> Int {
        guard let place = state.places[month.key], let dates = contents.months[month]?.dates else { return 0 }
        return dates.filter { $0 <= place }.count
    }

    /// The next older month.
    func month(after month: Month) -> Month? { contents.months.keys.filter { $0 < month }.max() }

    func items(in scope: Scope) -> [Item] {
        switch scope {
        case .all: return items
        case .random: return items.shuffled()
        case .longestVideos:
            return items.filter { $0.info.kind == .video }.sorted { $0.info.duration > $1.info.duration }
        case .largest:
            return items.filter { sizes[$0.id] != nil }.sorted { sizes[$0.id]! > sizes[$1.id]! }
        case .recent, .quickSeries, .oldScreenshots, .shortVideos: return (contents.targets[scope] ?? []).compactMap { item($0) }
        case .largeVideos:
            return items(in: .largest).filter { $0.info.kind == .video && sizes[$0.id]! >= Target.largeVideo }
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
        if missedChange { await load(await PhotoLibrary.fetch()) }
        phase = .ready
        if loaded.recovered {
            Presenter.alert("Your saved progress couldn't be read, so the review starts from the beginning. No photos were deleted.")
        }
    }

    // MARK: Reviewing

    /// Starts at the beginning of the scope, or at one item. `ids` is for lists that are already on screen.
    func review(_ scope: Scope, ids: [String]? = nil, isReversed: Bool = false, from first: String? = nil) {
        deck = Deck(
            scope: scope, ids: ids ?? items(in: scope).map(\.id), isReversed: isReversed, from: first,
            isQueued: state.isQueued)
        feed.isPaused = true
    }

    /// The first item after the place reached in this month, if it was started, not finished,
    /// and that is further than where the deck is now.
    var resumePoint: (id: String, number: Int)? {
        guard let deck, !deck.isReversed, !deck.startsAtChoice, case .month(let month) = deck.scope,
              let place = state.places[month.key] else { return nil }
        let index = deck.ids[deck.position...].firstIndex { id in
            (item(id)?.info.date ?? .distantPast) > place && !state.isQueued(id)
        }
        return index.flatMap { $0 > deck.position ? (deck.ids[$0], $0 + 1) : nil }
    }

    func startOver() {
        guard let deck else { return }
        if case .month(let month) = deck.scope {
            state.setPlace(nil, in: month)
            save()
        }
        restart(deck, isReversed: deck.isReversed)
    }

    func reverseDeck() {
        if let deck { restart(deck, isReversed: !deck.isReversed) }
    }

    /// The same items again, also in a random mix.
    private func restart(_ deck: Deck, isReversed: Bool) {
        review(deck.scope, ids: deck.isReversed ? deck.ids.reversed() : deck.ids, isReversed: isReversed)
    }

    func jump(to id: String) { deck?.jump(to: id) }

    /// The current item of the deck and the next few.
    func upcoming() -> [Item] {
        (deck?.upcoming(5, isQueued: state.isQueued) ?? []).compactMap { item($0) }
    }

    func closeDeck() {
        if let deck, let id = deck.current ?? deck.previous { lastExit = DeckExit(scope: deck.scope, id: id) }
        deck = nil
        feed.isPaused = false
    }

    /// Decides the item on screen. Returns false if iOS wouldn't allow deleting it.
    func swipe(_ decision: Decision, _ item: Item) -> Bool {
        guard deck?.current == item.id else { return false }
        if decision == .chute, !canDelete(item) { return false }
        decide(decision == .chute, item)
        return true
    }

    /// Queues or keeps the current item, remembers how to undo that, and moves on.
    private func decide(_ isQueued: Bool, _ item: Item) {
        guard let deck else { return }
        let wasQueued = state.isQueued(item.id)
        var place: Date?
        setQueued(isQueued, item)
        if case .month(let month) = deck.scope {
            place = state.places[month.key]
            let reached = place ?? .distantPast
            if deck.isReversed {
                // Newest first, "everything before this" is only true once all of it is done.
                let decided = Set(deck.actions.map(\.id)).union([item.id])
                if deck.ids.last == item.id, let newest = self.item(deck.ids.first)?.info.date,
                   deck.followsOn(isDone: { decided.contains($0) || state.isQueued($0) }) {
                    state.reach(newest, in: month)
                    save()
                }
            } else if let date = item.info.date, deck.followsOn(isDone: { id in
                state.isQueued(id) || (self.item(id)?.info.date).map { $0 <= reached } ?? true
            }) {
                state.reach(date, in: month)
                save()
            }
        }
        self.deck?.advance(wasQueued: wasQueued, place: place, isQueued: state.isQueued)
    }

    /// Steps back to look. The chute stays as it is. Returns the item before that one.
    func goBack() -> Item? {
        deck?.goBack()
        return item(deck?.previous)
    }

    /// Takes back the last decision and returns to its item.
    func undo() -> Item? {
        guard let last = deck?.actions.last, !submitted.contains(last.id), let action = deck?.undo() else { return nil }
        if let item = item(action.id) { setQueued(action.wasQueued, item) }
        if let deck, case .month(let month) = deck.scope {
            state.setPlace(action.place, in: month)
            save()
        }
        return item(deck?.previous)
    }

    /// Changes the chute from outside the swiping. An open deck moves on if its current item was queued.
    func setQueued(_ isQueued: Bool, for items: [Item]) {
        for item in items where !submitted.contains(item.id) && state.isQueued(item.id) != isQueued {
            if isQueued, !canDelete(item) { return }
            if isQueued, deck?.current == item.id { decide(true, item) } else { setQueued(isQueued, item) }
        }
    }

    /// After a smaller copy was saved. Whoever is looking at the original stays there.
    func queueOriginal(_ id: String) {
        if let item = item(id), item.asset.canPerform(.delete) { setQueued(true, item) }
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

        let assets = await PhotoLibrary.withHiddenFrames(batch.map(\.asset)).filter { $0.canPerform(.delete) }
        let ids = Array(Set(assets.map(\.localIdentifier)))
        let bytes = await SizeIndex.shared.sizes(of: assets).values.reduce(0, +)
        do {
            try await PhotoLibrary.delete(ids)
        } catch {
            // The chute stays as it was.
            if (error as? PHPhotosError)?.code != .userCancelled {
                Presenter.alert("Nothing was deleted. \(error.localizedDescription)")
            }
            return
        }

        state.markDeleted(ids, bytes: bytes)
        saveNow()
        chute.removeAll { submitted.contains($0.id) }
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
        missedChange = false
        let loaded = await PhotoLibrary.contents(of: newResult)
        guard current == generation else { return }
        isLoading = false
        contents = loaded
        favourites = [:]
        chute = state.chute.compactMap { item($0) }
        deck?.keepOnly({ loaded.indexByID[$0] != nil }, isQueued: state.isQueued)
        version += 1
        loadAlbums()
    }

    private func loadAlbums() {
        albumTask?.cancel()
        albumTask = Task {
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
        // Hearts and edits change items in place. Anything else is read again.
        let onlyEdits = details.hasIncrementalChanges && !details.hasMoves && !isLoading
            && (details.insertedIndexes?.isEmpty ?? true) && (details.removedIndexes?.isEmpty ?? true)
        if onlyEdits, replace(details.changedObjects) {
            self.result = details.fetchResultAfterChanges
            version += 1
        } else {
            await load(details.fetchResultAfterChanges)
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
        let infos = items.map(\.info)
        let series = Set(contents.targets[.quickSeries] ?? [])
        // The longest videos hold the most, so they are measured first.
        let assets = items.sorted { $0.info.duration > $1.info.duration }.map(\.asset)
        if stats == nil { stats = await Self.stats(infos, sizes, series) }
        measured = 0
        let found = await SizeIndex.shared.sizes(of: assets) { done, sizes in
            Task {
                let partial = await Self.stats(infos, sizes, series)
                await MainActor.run {
                    guard self.measured != nil else { return }
                    self.stats = partial
                    self.measured = done
                }
            }
        }
        guard !Task.isCancelled else { return }
        sizes = found
        stats = await Self.stats(infos, found, series)
        measured = nil
    }

    nonisolated private static func stats(
        _ infos: [MediaInfo], _ sizes: [String: Int64], _ series: Set<String>
    ) async -> LibraryStats {
        LibraryStats(infos, sizes: sizes, series: series)
    }

    // MARK: Saving

    /// Waits for a short pause, so that fast swiping never competes with writing.
    private func save() {
        saveTask?.cancel()
        saveTask = Task {
            try? await Task.sleep(nanoseconds: 300_000_000)
            guard !Task.isCancelled else { return }
            let snapshot = state
            let store = self.store
            do {
                try await Self.write(snapshot, store)
            } catch {
                Presenter.alert("Progress couldn't be saved. \(error.localizedDescription)")
            }
        }
    }

    nonisolated private static let saveQueue = DispatchQueue(label: "review-save")

    /// One queue for every write, so an older file can never replace a newer one.
    nonisolated private static func write(_ state: ReviewState, _ store: ReviewStore) async throws {
        try await withCheckedThrowingContinuation { (done: CheckedContinuation<Void, Error>) in
            saveQueue.async { done.resume(with: Result { try store.save(state) }) }
        }
    }

    /// For moments when the app may be closed next.
    func saveNow() {
        guard hasStarted else { return }
        saveTask?.cancel()
        let snapshot = state
        Self.saveQueue.sync { try? store.save(snapshot) }
    }
}

extension GalleryModel: PHPhotoLibraryChangeObserver {
    nonisolated func photoLibraryDidChange(_ changeInstance: PHChange) {
        Task { @MainActor in await self.libraryChanged(changeInstance) }
    }
}
