import Photos
import SwiftUI

/// The library, every decision, and the deck being reviewed. All screens read from here.
@MainActor
final class GalleryModel: NSObject, ObservableObject {
    enum Phase { case welcome, loading, denied, ready }

    struct MonthSummary: Identifiable {
        let month: Month
        let total: Int
        let left: Int
        let cover: PHAsset?
        var id: Month { month }
    }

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
    @Published private var state = ReviewState()
    /// Hearts tapped here that the library hasn't reported back yet.
    @Published private var favourites: [String: Bool] = [:]

    private let store = ReviewStore.standard
    private let monthKey = "selectedMonth"
    private var contents = PhotoLibrary.Contents()
    private var left: [Month: Int] = [:]
    /// Items in the delete request iOS is working on. They can't change until it answers.
    private var submitted: Set<String> = []
    private var result: PHFetchResult<PHAsset>?
    private var hasStarted = false
    private var isLoading = false
    private var missedChange = false
    private var generation = 0
    private var saveTask: Task<Void, Never>?
    private var albumTask: Task<Void, Never>?

    // MARK: Reading

    var items: [Item] { contents.items }
    var deletedCount: Int { state.deletedCount }
    var deletedBytes: Int64 { state.deletedBytes }
    var totalLeft: Int { left.values.reduce(0, +) }

    func item(_ id: String?) -> Item? {
        id.flatMap { contents.indexByID[$0] }.map { contents.items[$0] }
    }

    func decision(for id: String) -> Decision? { state.decision(for: id) }
    func isFavourite(_ item: Item) -> Bool { favourites[item.id] ?? item.info.isFavourite }
    func summary(of category: Category) -> PhotoLibrary.Summary? { contents.categories[category] }

    /// Newest first.
    var months: [MonthSummary] {
        contents.months.keys.sorted(by: >).map { month in
            let summary = contents.months[month]
            return MonthSummary(
                month: month, total: summary?.count ?? 0, left: left[month] ?? 0, cover: summary?.cover)
        }
    }

    /// The month to offer first: the one reviewed last, or else the newest with something left.
    var suggestedMonth: MonthSummary? {
        let open = months.filter { $0.left > 0 }
        let last = UserDefaults.standard.string(forKey: monthKey).flatMap(Month.init(key:))
        return open.first { $0.month == last } ?? open.first
    }

    /// The next older month with something left, or else the newest one.
    func month(after month: Month) -> MonthSummary? {
        let open = months.filter { $0.left > 0 && $0.month != month }
        return open.first { $0.month < month } ?? open.first
    }

    func items(in scope: Scope) -> [Item] {
        switch scope {
        case .all: return items
        case .random: return items.shuffled()
        case .longestVideos:
            return items.filter { $0.info.kind == .video }.sorted { $0.info.duration > $1.info.duration }
        case .month(let month): return items.filter { $0.info.month == month }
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

    /// Starts a deck with everything undecided in the scope, optionally beginning at one item.
    func review(_ scope: Scope, from first: String? = nil) {
        let all = items(in: scope)
        var upcoming = all.map(\.id).filter { state.decision(for: $0) == nil || $0 == first }
        if let first, let index = upcoming.firstIndex(of: first) {
            upcoming = Array(upcoming[index...] + upcoming[..<index])
        }
        let members = Set(all.map(\.id))
        let passed = state.history.filter { members.contains($0) && $0 != first && !submitted.contains($0) }
        if case .month(let month) = scope { UserDefaults.standard.set(month.key, forKey: monthKey) }
        deck = Deck(scope: scope, passed: passed, upcoming: upcoming)
    }

    func closeDeck() { deck = nil }

    /// Decides the item on screen. Returns false if iOS wouldn't allow deleting it.
    func swipe(_ decision: Decision, _ item: Item) -> Bool {
        guard deck?.current == item.id else { return false }
        if decision == .chute, !canDelete(item) { return false }
        apply(decision, to: item)
        deck?.advance()
        return true
    }

    /// Steps back to the previous item and makes it undecided. Returns the one before it.
    func goBack() -> Item? {
        guard let previous = deck?.previous, !submitted.contains(previous) else { return nil }
        deck?.goBack()
        if let item = item(previous) { apply(nil, to: item) }
        return item(deck?.previous)
    }

    /// Decides items outside the swiping itself. An open deck follows along.
    func set(_ decision: Decision?, for items: [Item]) {
        for item in items where !submitted.contains(item.id) && state.decision(for: item.id) != decision {
            if decision == .chute, !canDelete(item) { return }
            apply(decision, to: item)
            if decision == nil { deck?.bringBack(item.id) } else { deck?.markPassed(item.id) }
        }
    }

    private func canDelete(_ item: Item) -> Bool {
        if item.asset.canPerform(.delete) { return true }
        Presenter.alert("iOS doesn't allow this item to be deleted.")
        return false
    }

    private func apply(_ decision: Decision?, to item: Item) {
        let old = state.decision(for: item.id)
        guard old != decision else { return }
        state.set(decision, for: item.id)
        if old == nil { left[item.info.month, default: 1] -= 1 }
        if decision == nil { left[item.info.month, default: 0] += 1 }
        if old == .chute { chute.removeAll { $0.id == item.id } }
        if decision == .chute { chute.append(item) }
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
        let batch = chute.filter { $0.asset.canPerform(.delete) }
        let ids = batch.map(\.id)
        let blocked = chute.count - ids.count
        guard !ids.isEmpty else { return Presenter.alert("iOS doesn't allow these items to be deleted.") }

        isEmptying = true
        submitted = Set(ids)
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

        let bytes = await SizeIndex.shared.sizes(of: batch.map(\.asset)).values.reduce(0, +)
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
        if blocked > 0 {
            Presenter.alert("\(itemCount(blocked)) left in the chute because iOS doesn't allow deleting them.")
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
        left = loaded.months.mapValues(\.count)
        for item in loaded.items where state.decision(for: item.id) != nil {
            left[item.info.month, default: 1] -= 1
        }
        chute = state.chute.compactMap { item($0) }
        deck?.keepOnly { loaded.indexByID[$0] != nil }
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
