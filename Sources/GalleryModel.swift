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
    /// Which videos were made smaller, and which could be.
    let videos = VideoStates()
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
    @Published private var state = ReviewState() {
        didSet {
            doneCounts = nil
            decisions += 1
        }
    }
    /// Grows with every decision, so a screen can tell that it is out of date.
    private(set) var decisions = 0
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
    /// The first open item of the deck, as long as nothing before it can have changed.
    private var knownOpen: (deck: UUID, reopened: Int, index: Int?)?
    /// Went to the trash by itself while it was on screen, because its smaller copy was finished.
    private var trashedOnScreen: String?
    private var hasTidied = false
    private var hasSoughtCopies = false
    private var hasWarnedAboutSaving = false

    override init() {
        super.init()
        shrinks.model = self
        similar.model = self
        videos.model = self
        // On This Day is another one after midnight.
        NotificationCenter.default.addObserver(forName: .NSCalendarDayChanged, object: nil, queue: .main) { [weak self] _ in
            Task { @MainActor [weak self] in self?.reloadSoon() }
        }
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

    private static let openedKey = "openedMonths"
    /// Months someone went through on purpose, the latest first. Random also touches others.
    private var openedMonths: [String] {
        let defaults = UserDefaults.standard
        return defaults.stringArray(forKey: Self.openedKey) ?? defaults.string(forKey: "lastMonth").map { [$0] } ?? []
    }

    /// The month to go on with.
    func startedMonth(in months: [MonthSummary]) -> MonthSummary? {
        let started = Dictionary(months.filter(\.isStarted).map { ($0.month.key, $0) }, uniquingKeysWith: { first, _ in first })
        return openedMonths.lazy.compactMap { started[$0] }.first
    }

    /// The next older month that isn't finished. After the oldest one, it goes on with the newest.
    func month(after month: Month) -> Month? {
        let open = months.filter { $0.month != month && !$0.isFinished }
        return (open.first { $0.month < month } ?? open.first)?.month
    }

    func isFinished(_ month: Month) -> Bool { months.first { $0.month == month }?.isFinished ?? true }

    func items(in scope: Scope) -> [Item] {
        switch scope {
        case .all: return items
        case .random:
            // What was decided before doesn't come back, until nothing else is left.
            let open = items.filter { !state.isDone($0.id) }
            return (open.isEmpty ? items : open).shuffled()
        case .largest:
            return items.compactMap { item in sizes[item.id].map { (item, $0) } }.sorted { $0.1 > $1.1 }.map(\.0)
        case .recent, .oldScreenshots, .shortVideos: return (contents.targets[scope] ?? []).compactMap { item($0) }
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
        #if DEBUG
        // As version 1.8 left it: a copy in 720p, and the larger original in the trash.
        if CommandLine.arguments.contains("-oldCopy") {
            let videos = items.filter { $0.info.kind == .video }
            func side(_ item: Item) -> Int { min(item.asset.pixelWidth, item.asset.pixelHeight) }
            if let large = videos.first(where: { side($0) == 1440 }), let small = videos.first(where: { side($0) == 720 }) {
                _ = await addSmaller(large.id, before: 2_400_000, after: 1_200_000, copy: small.id)
            }
        }
        #endif
        await shrinks.restore()
        if loaded.recovered {
            Presenter.alert("Your saved progress couldn't be read, so the review starts from the beginning. No photos were deleted.")
        }
    }

    // MARK: Reviewing

    /// Starts at the beginning of the scope, or at one item. `ids` is for lists that are already on screen.
    func review(
        _ scope: Scope, part: MediaFilter = .all, ids: [String]? = nil, isReversed: Bool = false, from first: String? = nil
    ) {
        // A list on screen can be a moment older than the library.
        let ids = (ids ?? items(in: scope).map(\.id)).filter { item($0) != nil }
        deck = Deck(scope: scope, part: part, ids: ids, isReversed: isReversed, from: first, isSkipped: state.isQueued)
        feed.isPaused = true
    }

    /// Continues a month with what is still open.
    func resume(_ month: Month) {
        review(.month(month))
        continueOpen()
    }

    /// Goes on with what nobody has decided yet. Everything else is left out, also when swiping back.
    func continueOpen() { deck?.continueOpen(isDone: state.isDone) }

    /// The whole set again.
    func showAll() { deck?.showAll() }

    /// Swiping passes over what is in the trash.
    private var isSkipped: Deck.Test { state.isQueued }

    /// The first item nobody has decided yet, if that isn't where the deck is now.
    var resumePoint: (id: String, number: Int)? {
        guard let deck, let index = deck.resumePoint(firstOpen: firstOpen(in: deck)) else { return nil }
        return (deck.ids[index], index + 1)
    }

    /// Asked for on every swipe, so it doesn't start from the beginning each time.
    private func firstOpen(in deck: Deck) -> Int? {
        var start: Int? = 0
        if let knownOpen, knownOpen.deck == deck.version, knownOpen.reopened == state.reopened.value { start = knownOpen.index }
        let index = start.flatMap { deck.firstOpen(from: $0, isDone: state.isDone) }
        knownOpen = (deck.version, state.reopened.value, index)
        return index
    }

    /// The item to swipe back to. Never one in the trash.
    var previous: Item? { item(deck?.previous(isQueued: state.isQueued)) }

    /// What was passed over by jumping ahead.
    var openInDeck: Int { deck?.all.reduce(0) { $0 + (state.isDone($1) ? 0 : 1) } ?? 0 }

    /// How many items of the deck starting over would forget.
    var keptInDeck: Int { deck?.all.filter { state.reviewed.contains($0) && !state.isQueued($0) }.count ?? 0 }

    /// Forgets what was kept in here and goes to the start. The trash stays as it is.
    func startOver() -> Deck.Action? {
        guard let deck else { return nil }
        let action = Deck.Action(place: deck.current, changes: deck.all.filter(state.reviewed.contains).map {
            Deck.Change(id: $0, wasQueued: state.isQueued($0), wasReviewed: true, isQueued: state.isQueued($0))
        })
        if !action.changes.isEmpty {
            state.setReviewed(false, action.changes.map(\.id))
            self.deck?.note(action)
            saveReviewed()
        }
        self.deck?.restart(isSkipped: isSkipped)
        return action.changes.isEmpty ? nil : action
    }

    func reverseDeck() { deck?.reverse(isDone: state.isDone, isSkipped: isSkipped) }

    func jump(to id: String) { deck?.jump(to: id) }

    /// Carries on from an item that was just put in the trash.
    func moveOn(from id: String) {
        deck?.jump(to: id)
        deck?.pass(isSkipped: isSkipped)
    }

    /// The current item of the deck and the next few.
    func upcoming() -> [Item] {
        (deck?.upcoming(5, isSkipped: isSkipped) ?? []).compactMap { item($0) }
    }

    func closeDeck() {
        if let deck, let id = deck.current ?? deck.last { lastExit = DeckExit(scope: deck.scope, id: id) }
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
        // Its smaller copy was finished a moment ago. Going on to the next one doesn't mean wanting both.
        let isPassed = !isQueued && trashedOnScreen == item.id && state.isQueued(item.id)
        var action = isPassed ? Deck.Action(place: nil, changes: []) : apply(isQueued, [item])
        action.place = item.id
        trashedOnScreen = nil
        if case .month(let month) = deck.scope, openedMonths.first != month.key {
            let others = openedMonths.filter { $0 != month.key }
            UserDefaults.standard.set([month.key] + others.prefix(20), forKey: Self.openedKey)
        }
        self.deck?.advance(action, isSkipped: isSkipped)
    }

    /// Makes one decision about these items and says how everything was before.
    private func apply(_ isQueued: Bool, _ items: [Item], asKept: Bool = true) -> Deck.Action {
        var action = Deck.Action(place: nil, changes: items.map {
            Deck.Change(id: $0.id, wasQueued: state.isQueued($0.id), wasReviewed: state.reviewed.contains($0.id), isQueued: isQueued)
        })
        let ids = items.map(\.id)
        var new = state
        if isQueued {
            // The whole burst goes, whatever was chosen from it before.
            for burst in items.filter(\.info.isBurst).compactMap(\.asset.burstIdentifier) where new.pickedFrames[burst] != nil {
                action.picks.append(Deck.Pick(burst: burst, was: new.pickedFrames[burst]))
                new.setPicked(nil, in: burst)
            }
        }
        new.setQueued(isQueued, ids)
        if !isQueued, asKept { new.setReviewed(true, ids) }
        let known = state
        state = new
        if isQueued {
            chute += items.filter { !known.isQueued($0.id) }
        } else {
            let gone = Set(ids)
            chute.removeAll { gone.contains($0.id) }
        }
        lastDeleted = 0
        saveReviewed()
        return action
    }

    /// Steps back to look. The chute stays as it is. Returns the item before that one.
    func goBack() -> Item? {
        deck?.goBack(isQueued: state.isQueued)
        return previous
    }

    /// Takes back the last decision, wherever it was made, and returns to its item.
    func undo() -> Deck.Action? {
        guard let last = deck?.actions.last, !last.changes.contains(where: { submitted.contains($0.id) }),
              let action = deck?.undo() else { return nil }
        restore(action)
        return action
    }

    /// The same from a message, which can also appear where there is no deck.
    func takeBack(_ action: Deck.Action) {
        guard !action.changes.contains(where: { submitted.contains($0.id) }) else { return }
        _ = deck?.take(action.changes.map(\.id))
        restore(action)
        if let place = action.place { jump(to: place) }
    }

    private func restore(_ action: Deck.Action) {
        state.restore(action)
        lastDeleted = 0
        showChute()
        saveReviewed()
    }

    /// Reads the trash from the state again. Single frames of a burst may have to be fetched first.
    private func showChute() {
        chute = state.chute.compactMap { item($0) }
        let missing = state.chute.filter { item($0) == nil }
        guard !missing.isEmpty else { return }
        Task {
            for item in await PhotoLibrary.items(missing) { frames[item.id] = item }
            chute = state.chute.compactMap { item($0) }
        }
    }

    /// Changes the chute from outside the swiping. An open deck moves on if its current item was queued.
    /// Returns what really changed, so that it can be taken back. Something put back counts as kept,
    /// because someone looked at it. That isn't so for all of them at once.
    @discardableResult
    func setQueued(_ isQueued: Bool, for items: [Item], asKept: Bool = true) -> Deck.Action {
        var changed: [Item] = []
        var refused = 0
        for item in items where !submitted.contains(item.id) && state.isQueued(item.id) != isQueued {
            // One item that iOS protects must not stop the others.
            if isQueued, !item.asset.canPerform(.delete) { refused += 1 } else { changed.append(item) }
        }
        if refused > 0 {
            Presenter.alert(refused == 1 && items.count == 1
                ? "iOS doesn't allow this item to be deleted." : "iOS doesn't allow deleting \(itemCount(refused)). The rest was moved.")
        }
        guard !changed.isEmpty else { return Deck.Action(place: nil, changes: []) }
        return record(apply(isQueued, changed, asKept: asKept))
    }

    /// Lets Undo know. The deck moves on if its item is in the trash now.
    private func record(_ action: Deck.Action) -> Deck.Action {
        var action = action
        if let current = deck?.current, action.changes.contains(where: { $0.id == current && $0.isQueued }) {
            action.place = current
            deck?.advance(action, isSkipped: isSkipped)
        } else {
            deck?.note(action)
        }
        return action
    }

    /// Keeps some of a group and puts the others in the trash, as one decision.
    func sort(_ items: [Item], keeping kept: Set<String>) -> Deck.Action {
        let items = items.filter { !submitted.contains($0.id) }
        var action = apply(true, items.filter { !kept.contains($0.id) && $0.asset.canPerform(.delete) })
        action.changes += apply(false, items.filter { kept.contains($0.id) }).changes
        return record(action)
    }

    // MARK: Smaller copies

    func hasSmallerCopy(_ id: String) -> Bool { state.hasSmallerCopy(id) }
    func smallerCopy(of id: String) -> String? { state.copy(of: id) }
    /// The size of the video this one was made from, if it is a smaller copy.
    func madeFrom(_ id: String) -> Int64? { state.made[id]?.before }

    /// An original and its smaller copy, if both are still there. It doesn't matter which of them is asked for.
    func pair(_ id: String) -> (original: Item, copy: Item)? {
        guard let original = state.copy(of: id) != nil ? id : state.original(of: id),
              let copy = state.copy(of: original), let first = item(original), let second = item(copy) else { return nil }
        return (first, second)
    }

    /// Takes the original back and puts its smaller copy in the trash. Nil if iOS doesn't allow that.
    func useOriginal(_ id: String) -> Deck.Action? {
        guard let pair = pair(id), !submitted.contains(pair.original.id), !submitted.contains(pair.copy.id), canDelete(pair.copy) else { return nil }
        return sort([pair.original, pair.copy], keeping: [pair.original.id])
    }

    /// Puts something back that has a smaller copy, after asking which of the two should stay.
    /// Returns what to say about it, or nil if someone changed their mind.
    @discardableResult
    func putBack(_ items: [Item], asKept: Bool = true) async -> (text: String, action: Deck.Action)? {
        let doubled = items.filter { state.isQueued($0.id) && pair($0.id)?.original.id == $0.id }
        var isBoth = false
        if !doubled.isEmpty {
            let isOne = doubled.count == 1
            let answer = await Presenter.ask(
                isOne ? "There is a smaller copy of this" : "\(doubled.count.formatted()) of these have smaller copies",
                "The \(isOne ? "copy is" : "copies are") in your library. Which should stay?",
                [(isOne ? "Only the Original" : "Only the Originals", .default), ("Both", .default)])
            guard let answer else { return nil }
            isBoth = answer == 1
        }
        let copies = isBoth ? [] : doubled.compactMap { pair($0.id)?.copy }
        // Someone may have taken their time to answer.
        let back = items.filter { state.isQueued($0.id) && !submitted.contains($0.id) }
        guard !back.isEmpty else { return nil }
        var action = apply(false, back, asKept: asKept)
        action.changes += apply(true, copies.filter { !submitted.contains($0.id) && $0.asset.canPerform(.delete) }).changes
        action = record(action)
        let count = items.count == 1 ? "Taken out of the trash" : "\(itemCount(back.count)) put back"
        return (count + (doubled.isEmpty ? "" : isBoth ? ". The smaller copy stays too" : ". The smaller copy is in there instead"), action)
    }

    /// Copies that an older version made in 720p although the original has more, with their originals.
    var coarseCopies: [(original: Item, copy: Item)] {
        state.made.keys.compactMap { pair($0) }.filter { pair in
            let sides = [pair.original, pair.copy].map { min($0.asset.pixelWidth, $0.asset.pixelHeight) }
            return pair.copy.info.kind == .video && sides[1] <= 720 && sides[0] > 730 && !shrinks.isBusy(pair.original.id)
        }.sorted { ($0.original.info.date ?? .distantPast) > ($1.original.info.date ?? .distantPast) }
    }

    /// The same without an original to make a better one from.
    var lostCoarseCopies: Int {
        state.made.keys.filter { id in
            guard let copy = item(id), copy.info.kind == .video, !state.isQueued(id), state.original(of: id) == nil else { return false }
            return min(copy.asset.pixelWidth, copy.asset.pixelHeight) <= 720
        }.count
    }

    /// After a smaller copy was saved. Whoever is looking at the original stays there. `old` is a worse copy, which
    /// goes to the trash. Returns whether the original is in the trash now.
    func addSmaller(_ id: String, before: Int64, after: Int64, copy: String?, replacing old: String? = nil) async -> Bool {
        var new = state
        new.addSmaller(id, before: before, after: after, copy: copy)
        // The copy isn't new to anyone, so it doesn't have to be decided again.
        if let copy { new.setReviewed(true, [copy]) }
        if let item = item(id), item.asset.canPerform(.delete), !new.isQueued(id) {
            new.setQueued(true, id)
            chute.append(item)
            lastDeleted = 0
            if deck?.current == id { trashedOnScreen = id }
        }
        if let old, old != copy, let item = item(old), item.asset.canPerform(.delete), !new.isQueued(old) {
            new.setQueued(true, old)
            chute.append(item)
        }
        state = new
        // The app may be in the background and closed at any moment.
        await write(withReviewed: true)
        return state.isQueued(id)
    }

    /// Versions before 1.7 didn't write down which item the copy is. It has the same date and length.
    private func findCopies() {
        guard !hasSoughtCopies, !contents.items.isEmpty else { return }
        hasSoughtCopies = true
        for (id, pair) in state.smaller where pair.copy == nil && pair.isCopyGone != true {
            guard let old = item(id), let date = old.info.date else { continue }
            let copy = items.first { item in
                guard item.id != id, let other = item.info.date, abs(other.timeIntervalSince(date)) < 1 else { return false }
                return old.info.kind == .video
                    ? item.info.kind == .video && abs(item.info.duration - old.info.duration) < 0.5 : item.info.kind == .photo
            }
            if let copy { state.setCopy(copy.id, of: id) }
        }
    }

    // MARK: Similar photos and bursts

    func isNotSimilar(_ ids: [String]) -> Bool { state.isNotSimilar(ids) }

    func setNotSimilar(_ isApart: Bool, _ ids: [String]) {
        if isApart { state.setNotSimilar(ids) } else { state.takeBackNotSimilar(ids) }
        save()
    }

    func pickedFrames(in burst: String?) -> [String]? { burst.flatMap { state.pickedFrames[$0] } }

    /// Keeps these frames of a burst and puts the others in the trash, one by one. All of that is one decision.
    func pick(_ kept: Set<String>, from all: [PHAsset], in burst: String) -> Deck.Action {
        let calendar = Calendar(identifier: .gregorian)
        var new = state
        var action = Deck.Action(place: nil, changes: [], picks: [Deck.Pick(burst: burst, was: state.pickedFrames[burst])])
        for asset in all where !submitted.contains(asset.localIdentifier) {
            let item = Item(asset, calendar: calendar)
            let isQueued = !kept.contains(item.id) && asset.canPerform(.delete)
            if contents.indexByID[item.id] == nil { frames[item.id] = item }
            action.changes.append(Deck.Change(
                id: item.id, wasQueued: new.isQueued(item.id), wasReviewed: new.reviewed.contains(item.id), isQueued: isQueued))
            new.setQueued(isQueued, item.id)
            if !isQueued { new.setReviewed(true, [item.id]) }
        }
        new.setPicked(all.map(\.localIdentifier).filter(kept.contains), in: burst)
        state = new
        lastDeleted = 0
        showChute()
        saveReviewed()
        // The burst on screen is decided now, also if its cover stays.
        guard let current = deck?.current, all.contains(where: { $0.localIdentifier == current }) else { return record(action) }
        action.place = current
        deck?.advance(action, isSkipped: isSkipped)
        return action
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
                    Presenter.alert("The favourite couldn't be changed. \(plainText(error))")
                }
            }
        }
    }

    // MARK: Emptying the chute

    func emptyChute() async {
        guard !isEmptying, !chute.isEmpty else { return }
        // One item that can't be deleted would make the whole batch fail.
        let busy = chute.filter { shrinks.isBusy($0.id) }.count
        var batch = chute.filter { $0.asset.canPerform(.delete) && !shrinks.isBusy($0.id) }
        let blocked = chute.count - batch.count - busy
        guard !batch.isEmpty else {
            return Presenter.alert(busy > 0
                ? "This is still being made smaller. Try again when that is finished."
                : "iOS doesn't allow these items to be deleted.")
        }
        let last = Set(state.lastVersions(among: batch.map(\.id)) { item($0) != nil })
        if !last.isEmpty {
            let isOne = last.count == 1
            let choice = await Presenter.ask(
                isOne ? "This is the last version" : "These are the last versions",
                "\(itemCount(last.count)) in the trash had a smaller copy, but \(isOne ? "that copy is" : "those copies are") gone, or in the trash as well. Nothing would be left.",
                [("Keep \(isOne ? "the Original" : "the Originals")", .default), ("Delete Anyway", .destructive)])
            guard let choice, !isEmptying else { return }
            if choice == 0 {
                setQueued(false, for: batch.filter { last.contains($0.id) })
                batch.removeAll { last.contains($0.id) }
                guard !batch.isEmpty else { return }
            }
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
                Presenter.alert("Nothing was deleted. \(plainText(error))")
            }
            return
        }

        state.markDeleted(ids, sizes: sizes)
        saveNow()
        chute.removeAll { submitted.contains($0.id) }
        for id in ids { frames[id] = nil }
        lastDeleted = ids.count
        Haptics.success()
        #if DEBUG
        Patience.makeRoom()
        #endif
        shrinks.goOn()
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
        findCopies()
        // With limited access, missing only means that it isn't shared with the app.
        if !hasTidied, !isLimited, !loaded.items.isEmpty {
            hasTidied = true
            Task { await tidy() }
            #if DEBUG
            // Something for the UI tests to find again on a smaller copy.
            if CommandLine.arguments.contains("-writeNotes") {
                for item in loaded.items where item.info.kind == .video && Int(item.info.duration.rounded()) == 3 {
                    Task { await VideoLibrary.write(.init(caption: "Test clip", keywords: ["colours"], stars: 4), to: item.id) }
                }
            }
            #endif
        }
        chute = state.chute.compactMap { item($0) }
        deck?.keepOnly({ item($0) != nil }, isSkipped: isSkipped)
        version += 1
        loadAlbums()
    }

    /// Forgets what was deleted while the app was closed. What is only hidden in Photos stays as it was decided.
    private func tidy() async {
        let hidden = await PhotoLibrary.existing(state.known.filter { item($0) == nil })
        if state.tidy(exists: { item($0) != nil || hidden.contains($0) }) { saveReviewed() }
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
        let left = isLimited ? [] : details.removedObjects.map(\.localIdentifier).filter { !submitted.contains($0) }
        if !left.isEmpty {
            Task {
                // Hiding a photo also takes it out of the list. It keeps what was decided about it.
                let hidden = await PhotoLibrary.existing(left)
                state.forget(left.filter { !hidden.contains($0) })
                saveReviewed()
            }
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
        // Later on, what was known before stays in view until the new numbers are complete.
        let isFirst = measuredVersion == nil
        if stats == nil || !isFirst { stats = await Self.stats(infos, sizes) }
        if isFirst { measured = 0 }
        let busy = Busy()
        let found = await SizeIndex.shared.sizes(of: assets) { done, sizes in
            // One at a time and not too often. Adding everything up again takes longer than reading.
            guard isFirst, busy.begin() else { return }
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
        switch result {
        case .success: hasWarnedAboutSaving = false
        case .failure(let error):
            // Once is enough. It is tried again with every decision.
            guard !hasWarnedAboutSaving else { return }
            hasWarnedAboutSaving = true
            Presenter.alert("Progress couldn't be saved. \(plainText(error))")
        }
    }

    /// For moments when the app may be closed next.
    func saveNow() {
        guard hasStarted else { return }
        saveTask?.cancel()
        reviewedTask?.cancel()
        let snapshot = state
        let isSaved = Self.saveQueue.sync { (try? store.save(snapshot)) != nil }
        // Nobody sees a message while leaving. The next save tries again, and tells.
        if !isSaved { hasWarnedAboutSaving = false }
    }

    // MARK: Backup

    func makeBackup() async throws -> Data {
        let state = self.state
        let marks = Dictionary(Backup.ids(in: state).compactMap { id in item(id).flatMap { item in Self.mark(item.asset).map { (id, $0) } } },
                               uniquingKeysWith: { first, _ in first })
        return try await Task.detached { try Backup(state) { marks[$0] }.data }.value
    }

    /// Adds what is in the file to what is known here. Returns what to tell about it.
    func restore(_ data: Data) async throws -> String {
        let backup = try await Task.detached { try Backup.read(data) }.value
        let here = await PhotoLibrary.existing(backup.ids)
        let isSame = here.count == backup.ids.count
        let library = isSame ? [] : items.compactMap { item in Self.mark(item.asset).map { (id: item.id, mark: $0) } }
        let found = await Task.detached { backup.state(exists: here.contains, library: library) }.value
        state.merge(found.state)
        lastDeleted = 0
        showChute()
        saveNow()
        let text = "Restored: \(itemCount(found.state.reviewed.count)) kept and \(itemCount(found.state.chute.count)) in the trash."
        guard found.missing > 0 else { return text }
        return text + " \(itemCount(found.missing)) from the backup \(found.missing == 1 ? "isn't" : "aren't") in this library"
            + (isLimited ? " or not shared with PhotoChute." : ".")
    }

    private static func mark(_ asset: PHAsset) -> String? {
        Backup.mark(date: asset.creationDate, width: asset.pixelWidth, height: asset.pixelHeight,
                    isVideo: asset.mediaType == .video, seconds: asset.duration)
    }
}

extension GalleryModel: PHPhotoLibraryChangeObserver {
    nonisolated func photoLibraryDidChange(_ changeInstance: PHChange) {
        Task { @MainActor in await self.libraryChanged(changeInstance) }
    }
}
