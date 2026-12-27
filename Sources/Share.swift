import Photos
import SwiftUI

/// Copies originals to a temporary folder, because other apps can't read the photo library.
enum ShareExport {
    static let folder = FileManager.default.temporaryDirectory
        .appendingPathComponent("Share", isDirectory: true)

    /// Clears anything a crash left behind.
    static func purge() { try? FileManager.default.removeItem(at: folder) }

    static func export(_ assets: [PHAsset]) async throws -> (folder: URL, files: [URL]) {
        let target = folder.appendingPathComponent(UUID().uuidString, isDirectory: true)
        do {
            var files: [URL] = []
            for (index, asset) in assets.enumerated() {
                try Task.checkCancellation()
                let place = target.appendingPathComponent(String(index), isDirectory: true)
                try FileManager.default.createDirectory(at: place, withIntermediateDirectories: true)
                files += try await export(asset, to: place)
            }
            guard !files.isEmpty else { throw CocoaError(.fileNoSuchFile) }
            return (target, files)
        } catch {
            try? FileManager.default.removeItem(at: target)
            throw error
        }
    }

    private static func export(_ asset: PHAsset, to place: URL) async throws -> [URL] {
        let all = await Aside.run { PHAssetResource.assetResources(for: asset) }
        // Edited files are all called FullSizeRender, so the original name is used.
        let original = all.first { $0.type == .photo || $0.type == .video }?.originalFilename ?? "Photo"
        let name = (original as NSString).deletingPathExtension
        var files: [URL] = []
        for resource in resources(of: asset, in: all) {
            let url = place.appendingPathComponent(name)
                .appendingPathExtension((resource.originalFilename as NSString).pathExtension)
            let options = PHAssetResourceRequestOptions()
            options.isNetworkAccessAllowed = true
            try await PHAssetResourceManager.default().writeData(for: resource, toFile: url, options: options)
            files.append(url)
        }
        return files
    }

    /// The edited version if there is one. A Live Photo gives a photo and a video.
    private static func resources(of asset: PHAsset, in all: [PHAssetResource]) -> [PHAssetResource] {
        func first(_ types: [PHAssetResourceType]) -> PHAssetResource? {
            types.lazy.compactMap { type in all.first { $0.type == type } }.first
        }
        if asset.mediaType == .video { return [first([.fullSizeVideo, .video])].compactMap { $0 } }
        var chosen = [first([.fullSizePhoto, .photo])]
        if asset.mediaSubtypes.contains(.photoLive) { chosen.append(first([.fullSizePairedVideo, .pairedVideo])) }
        return chosen.compactMap { $0 }
    }
}

/// Prepares the files and shows the share sheet. If that takes a while, it says so and can be stopped.
@MainActor
func share(_ items: [Item]) async {
    guard !items.isEmpty else { return }
    let assets = items.map(\.asset)
    let work = Task.detached { try await ShareExport.export(assets) }
    let note = UIAlertController(
        title: "Preparing \(itemCount(items.count))", message: "Originals in iCloud are loaded first.", preferredStyle: .alert)
    note.addAction(UIAlertAction(title: "Cancel", style: .cancel) { _ in work.cancel() })
    let timer = Task {
        try await Task.sleep(nanoseconds: 700_000_000)
        Presenter.front?.present(note, animated: true)
    }
    let result = await work.result
    timer.cancel()
    if note.presentingViewController != nil, !note.isBeingDismissed {
        await withCheckedContinuation { done in note.dismiss(animated: true) { done.resume() } }
    }
    switch result {
    case .success(let export):
        guard !work.isCancelled else {
            try? FileManager.default.removeItem(at: export.folder)
            return
        }
        let sheet = UIActivityViewController(activityItems: export.files, applicationActivities: nil)
        sheet.completionWithItemsHandler = { activity, completed, _, _ in
            // Also called when one app is cancelled while the sheet stays open.
            if completed || activity == nil { try? FileManager.default.removeItem(at: export.folder) }
        }
        let front = Presenter.front
        sheet.popoverPresentationController?.sourceView = front?.view
        front?.present(sheet, animated: true)
    case .failure(let error):
        if !work.isCancelled { Presenter.alert("This couldn't be shared. \(error.localizedDescription)") }
    }
}
