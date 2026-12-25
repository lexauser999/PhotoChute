import Photos

struct Photo: Identifiable {
    let id: String
    let asset: PHAsset
    let month: Month
}

/// PhotoKit work that must stay off the main actor. `performChanges` runs its block on a background queue.
enum PhotoLibrary {
    struct Contents {
        let result: PHFetchResult<PHAsset>
        /// Newest first.
        let photos: [Photo]
    }

    static func load() async -> Contents {
        let options = PHFetchOptions()
        options.sortDescriptors = [NSSortDescriptor(key: "creationDate", ascending: false)]
        options.includeAssetSourceTypes = .typeUserLibrary
        return await contents(of: PHAsset.fetchAssets(with: .image, options: options))
    }

    static func contents(of result: PHFetchResult<PHAsset>) async -> Contents {
        let calendar = Calendar(identifier: .gregorian)
        var photos: [Photo] = []
        photos.reserveCapacity(result.count)
        result.enumerateObjects { asset, _, _ in
            photos.append(Photo(
                id: asset.localIdentifier, asset: asset,
                month: Month(asset.creationDate, calendar: calendar)))
        }
        return Contents(result: result, photos: photos)
    }

    /// Deletes everything in one change, so iOS asks once and it all succeeds or all fails.
    static func delete(_ ids: [String]) async throws {
        try await PHPhotoLibrary.shared().performChanges {
            let assets = PHAsset.fetchAssets(withLocalIdentifiers: ids, options: nil)
            PHAssetChangeRequest.deleteAssets(assets)
        }
    }
}
