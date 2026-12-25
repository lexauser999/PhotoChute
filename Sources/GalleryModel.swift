import Photos
import SwiftUI

@MainActor
final class GalleryModel: NSObject, ObservableObject {
    enum Phase { case loading, denied, ready }
    enum Decision { case keep, chute }

    struct MonthSummary: Identifiable {
        let month: Month
        let total: Int
        let left: Int
        let cover: PHAsset
        var id: Month { month }
    }

    @Published private(set) var phase = Phase.loading
    @Published private(set) var isLimited = false
    /// The month being reviewed, or nil for the whole library.
    @Published private(set) var selectedMonth: Month?
    /// Photos not reviewed yet in the selected month. The first one is on screen.
    @Published private(set) var pending: [Photo] = []
    /// Queued photos that are still in the library, from every month.
    @Published private(set) var chute: [Photo] = []
    @Published private(set) var isEmptying = false
    /// iOS has not answered the delete request for a while.
    @Published private(set) var isDeleteSlow = false
    /// Size of the batch that was just deleted.
    @Published private(set) var lastDeleted = 0
    @Published private var state = ReviewState()
    @Published var alertMessage: String?

    private let store = ReviewStore.standard
    private let monthKey = "selectedMonth"
    private var library: PhotoLibrary.Contents?
    private var photosByID: [String: Photo] = [:]
    private var totals: [Month: Int] = [:]
    private var left: [Month: Int] = [:]
    private var covers: [Month: PHAsset] = [:]
    /// Photos in the delete request iOS is working on. They can't change until it answers.
    private var submitted: Set<String> = []
    private var generation = 0
    private var needsSave = false
    private var isSaving = false

    // MARK: Derived

    var canUndo: Bool { undoable != nil }
    var hasReviewed: Bool { !state.history.isEmpty }
    var deletedCount: Int { state.deletedCount }

    /// Photos in the selected month, reviewed or not.
    var total: Int { selectedMonth.map { totals[$0] ?? 0 } ?? library?.photos.count ?? 0 }

    var queuedInSelection: Int {
        guard let selectedMonth else { return chute.count }
        return chute.filter { $0.month == selectedMonth }.count
    }

    /// Newest first.
    var months: [MonthSummary] {
        totals.keys.sorted(by: >).compactMap { month in
            guard let total = totals[month], let cover = covers[month] else { return nil }
            return MonthSummary(month: month, total: total, left: left[month] ?? 0, cover: cover)
        }
    }

    /// The next older month with something left, or else the newest one.
    var nextMonth: Month? {
        guard let selectedMonth else { return nil }
        let open = left.filter { $0.value > 0 && $0.key != selectedMonth }.keys.sorted(by: >)
        return open.first { $0 < selectedMonth } ?? open.first
    }

    private var undoable: Photo? {
        for id in state.history.reversed() where !submitted.contains(id) {
            if let photo = photosByID[id] { return photo }
        }
        return nil
    }

    // MARK: Starting

    func start() async {
        guard library == nil else { return }
        let status = await PHPhotoLibrary.requestAuthorization(for: .readWrite)
        guard status == .authorized || status == .limited else {
            phase = .denied
            return
        }
        isLimited = status == .limited

        let loaded = store.load()
        state = loaded.state
        if loaded.recovered {
            alertMessage = "Your saved progress couldn't be read, so the review starts from the beginning. No photos were deleted."
        }
        selectedMonth = UserDefaults.standard.string(forKey: monthKey).flatMap(Month.init(key:))
        PHPhotoLibrary.shared().register(self)
        await reload { await PhotoLibrary.load() }
        phase = .ready
    }

    func select(_ month: Month?) {
        selectedMonth = month
        UserDefaults.standard.set(month?.key, forKey: monthKey)
        rebuild()
    }

    // MARK: Decisions

    func decide(_ decision: Decision, for photo: Photo) {
        guard pending.first?.id == photo.id else { return }
        pending.removeFirst()
        left[photo.month, default: 1] -= 1
        lastDeleted = 0
        switch decision {
        case .keep:
            state.keep(photo.id)
        case .chute:
            state.queue(photo.id)
            chute.append(photo)
        }
        save()
    }

    /// Reverts the latest decision whose photo still exists, and says what it was.
    @discardableResult
    func undo() -> (photo: Photo, decision: Decision)? {
        guard let photo = undoable else { return nil }
        let decision: Decision = state.kept.contains(photo.id) ? .keep : .chute
        // Follow the photo to its own month, so that it can be seen coming back.
        if let selectedMonth, selectedMonth != photo.month { select(photo.month) }
        putBack(photo)
        return (photo, decision)
    }

    /// Makes a photo unreviewed again, at the front of the review.
    func putBack(_ photo: Photo) {
        guard !submitted.contains(photo.id), state.isDecided(photo.id) else { return }
        state.clearDecision(photo.id)
        chute.removeAll { $0.id == photo.id }
        left[photo.month, default: 0] += 1
        if selectedMonth == nil || selectedMonth == photo.month {
            pending.insert(photo, at: 0)
        }
        save()
    }

    // MARK: Emptying the chute

    func emptyChute() async {
        guard !isEmptying, !chute.isEmpty else { return }
        // One photo that can't be deleted would make the whole batch fail.
        let ids = chute.filter { $0.asset.canPerform(.delete) }.map(\.id)
        let blocked = chute.count - ids.count
        guard !ids.isEmpty else {
            alertMessage = "iOS doesn't allow these photos to be deleted."
            return
        }

        isEmptying = true
        submitted = Set(ids)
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

        do {
            try await PhotoLibrary.delete(ids)
        } catch {
            // The chute stays as it was.
            if (error as? PHPhotosError)?.code != .userCancelled {
                alertMessage = "Nothing was deleted. \(error.localizedDescription)"
            }
            return
        }

        state.markDeleted(ids)
        save()
        lastDeleted = ids.count
        Haptics.success()
        await reload { await PhotoLibrary.load() }
        if blocked > 0 {
            alertMessage = "\(blocked) left in the chute because iOS doesn't allow deleting them."
        }
    }

    // MARK: Library

    private func reload(_ load: () async -> PhotoLibrary.Contents) async {
        generation += 1
        let current = generation
        let contents = await load()
        guard current == generation else { return }
        library = contents
        if let month = selectedMonth, !contents.photos.contains(where: { $0.month == month }) {
            selectedMonth = nil
        }
        rebuild()
    }

    /// Sorts the library into pending, queued and per-month counts.
    private func rebuild() {
        let photos = library?.photos ?? []
        let queued = Set(state.chute)
        var unreviewed: [Photo] = []
        photosByID = [:]
        photosByID.reserveCapacity(photos.count)
        totals = [:]
        left = [:]
        covers = [:]
        for photo in photos {
            photosByID[photo.id] = photo
            totals[photo.month, default: 0] += 1
            if covers[photo.month] == nil { covers[photo.month] = photo.asset }
            if queued.contains(photo.id) || state.kept.contains(photo.id) { continue }
            left[photo.month, default: 0] += 1
            if selectedMonth == nil || selectedMonth == photo.month { unreviewed.append(photo) }
        }
        // Don't swap the photo on screen when the library changes.
        if let onScreen = pending.first?.id,
           let index = unreviewed.firstIndex(where: { $0.id == onScreen }) {
            unreviewed.insert(unreviewed.remove(at: index), at: 0)
        }
        pending = unreviewed
        chute = state.chute.compactMap { photosByID[$0] }
    }

    private func libraryChanged(_ change: PHChange) async {
        guard let library, let details = change.changeDetails(for: library.result) else { return }
        let result = details.fetchResultAfterChanges
        await reload { await PhotoLibrary.contents(of: result) }
    }

    // MARK: Saving

    /// Writes one file at a time. Decisions made during a write are covered by the next one.
    private func save() {
        needsSave = true
        guard !isSaving else { return }
        isSaving = true
        Task {
            while needsSave {
                needsSave = false
                let snapshot = state
                let store = self.store
                do {
                    try await Task.detached { try store.save(snapshot) }.value
                } catch {
                    alertMessage = "Progress couldn't be saved. \(error.localizedDescription)"
                }
            }
            isSaving = false
        }
    }
}

extension GalleryModel: PHPhotoLibraryChangeObserver {
    nonisolated func photoLibraryDidChange(_ changeInstance: PHChange) {
        Task { @MainActor in await self.libraryChanged(changeInstance) }
    }
}
