import Photos
import SwiftUI

@MainActor
final class GalleryModel: NSObject, ObservableObject {
    enum Phase { case loading, denied, ready }
    enum Decision { case keep, chute }

    @Published private(set) var phase = Phase.loading
    @Published private(set) var isLimited = false
    /// Photos not reviewed yet. The first one is on screen.
    @Published private(set) var pending: [PHAsset] = []
    /// Queued photos that are still in the library.
    @Published private(set) var chute: [PHAsset] = []
    @Published private(set) var isEmptying = false
    @Published private var state = ReviewState()
    @Published var alertMessage: String?

    private let store = ReviewStore.standard
    private let saveQueue = DispatchQueue(label: "review-save")
    private var library: PHFetchResult<PHAsset>?
    private var generation = 0

    var canUndo: Bool { !state.history.isEmpty && !isEmptying }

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
        PHPhotoLibrary.shared().register(self)
        await show(PhotoLibrary.fetchPhotos())
        phase = .ready
    }

    // MARK: Decisions

    func decide(_ decision: Decision, for asset: PHAsset) {
        let id = asset.localIdentifier
        guard pending.first?.localIdentifier == id else { return }
        pending.removeFirst()
        switch decision {
        case .keep:
            state.keep(id)
        case .chute:
            state.queue(id)
            chute.append(asset)
        }
        save()
    }

    /// Reverts the latest decision whose photo can still be shown.
    func undo() {
        guard canUndo else { return }
        let found = PHAsset.fetchAssets(withLocalIdentifiers: state.history, options: nil)
        var byID: [String: PHAsset] = [:]
        found.enumerateObjects { asset, _, _ in byID[asset.localIdentifier] = asset }
        guard let id = state.history.last(where: { byID[$0] != nil }), let asset = byID[id] else {
            alertMessage = "The photos you reviewed last are no longer available."
            return
        }
        putBack(asset)
    }

    /// Returns a photo to the front of the review.
    func putBack(_ asset: PHAsset) {
        guard !isEmptying else { return }
        let id = asset.localIdentifier
        state.clearDecision(id)
        chute.removeAll { $0.localIdentifier == id }
        pending.removeAll { $0.localIdentifier == id }
        pending.insert(asset, at: 0)
        save()
    }

    // MARK: Emptying the chute

    func emptyChute() async {
        guard !isEmptying, !chute.isEmpty else { return }
        isEmptying = true
        defer { isEmptying = false }

        // One photo that can't be deleted would make the whole batch fail.
        let ids = chute.filter { $0.canPerform(.delete) }.map(\.localIdentifier)
        let blocked = chute.count - ids.count
        guard !ids.isEmpty else {
            alertMessage = "iOS doesn't allow these photos to be deleted."
            return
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

        state.forget(ids)
        save()
        await show(PhotoLibrary.fetchPhotos())
        if blocked > 0 {
            alertMessage = "\(blocked) left in the chute because iOS doesn't allow deleting them."
        }
    }

    // MARK: Library

    private func show(_ result: PHFetchResult<PHAsset>) async {
        library = result
        generation += 1
        let current = generation
        let assets = await PhotoLibrary.assets(in: result)
        guard current == generation else { return }

        let decided = state.decided
        let queued = Set(state.chute)
        var unreviewed: [PHAsset] = []
        var queuedByID: [String: PHAsset] = [:]
        for asset in assets {
            let id = asset.localIdentifier
            if queued.contains(id) {
                queuedByID[id] = asset
            } else if !decided.contains(id) {
                unreviewed.append(asset)
            }
        }
        // Don't swap the photo on screen when the library changes.
        if let onScreen = pending.first?.localIdentifier,
           let index = unreviewed.firstIndex(where: { $0.localIdentifier == onScreen }) {
            unreviewed.insert(unreviewed.remove(at: index), at: 0)
        }
        pending = unreviewed
        chute = state.chute.compactMap { queuedByID[$0] }
    }

    private func libraryChanged(_ change: PHChange) async {
        guard let library, let details = change.changeDetails(for: library) else { return }
        await show(details.fetchResultAfterChanges)
    }

    private func save() {
        let snapshot = state
        let store = self.store
        saveQueue.async { [weak self] in
            do {
                try store.save(snapshot)
            } catch {
                Task { @MainActor in
                    self?.alertMessage = "Progress couldn't be saved. \(error.localizedDescription)"
                }
            }
        }
    }
}

extension GalleryModel: PHPhotoLibraryChangeObserver {
    nonisolated func photoLibraryDidChange(_ changeInstance: PHChange) {
        Task { @MainActor in await self.libraryChanged(changeInstance) }
    }
}
