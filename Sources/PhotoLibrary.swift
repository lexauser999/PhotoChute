import Photos

/// PhotoKit calls that must stay off the main actor. `performChanges` runs its block on a background queue.
enum PhotoLibrary {
    static func fetchPhotos() -> PHFetchResult<PHAsset> {
        let options = PHFetchOptions()
        options.sortDescriptors = [NSSortDescriptor(key: "creationDate", ascending: false)]
        options.includeAssetSourceTypes = .typeUserLibrary
        return PHAsset.fetchAssets(with: .image, options: options)
    }

    static func assets(in result: PHFetchResult<PHAsset>) async -> [PHAsset] {
        var assets: [PHAsset] = []
        assets.reserveCapacity(result.count)
        result.enumerateObjects { asset, _, _ in assets.append(asset) }
        return assets
    }

    /// Deletes everything in one change, so iOS asks once and it all succeeds or all fails.
    static func delete(_ ids: [String]) async throws {
        try await PHPhotoLibrary.shared().performChanges {
            let assets = PHAsset.fetchAssets(withLocalIdentifiers: ids, options: nil)
            PHAssetChangeRequest.deleteAssets(assets)
        }
    }
}
