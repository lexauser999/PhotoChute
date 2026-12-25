import Photos

/// One photo or video in the library.
struct Item: Identifiable {
    let asset: PHAsset
    let info: MediaInfo
    var id: String { info.id }

    init(_ asset: PHAsset, calendar: Calendar) {
        self.asset = asset
        var info = MediaInfo(id: asset.localIdentifier)
        if let date = asset.creationDate {
            let parts = calendar.dateComponents([.year, .month, .day], from: date)
            info.date = date
            info.month = Month(year: parts.year ?? 0, month: parts.month ?? 0)
            info.day = parts.day ?? 0
        }
        let traits = asset.mediaSubtypes
        if asset.mediaType == .video {
            info.kind = .video
            info.duration = asset.duration
            info.isScreenCapture = traits.contains(.videoScreenRecording)
        } else {
            info.kind = traits.contains(.photoLive) ? .livePhoto : .photo
            info.isScreenCapture = traits.contains(.photoScreenshot)
            info.isPortrait = traits.contains(.photoDepthEffect)
            info.isPanorama = traits.contains(.photoPanorama)
            info.isBurst = asset.representsBurst
        }
        info.isFavourite = asset.isFavorite
        info.isLandscape = asset.pixelWidth >= asset.pixelHeight
        self.info = info
    }
}

struct Album: Identifiable {
    let id: String
    let title: String
    let count: Int
    let cover: PHAsset
    /// Made by iOS, such as Selfies.
    let isSmart: Bool
    var scope: Scope { .album(id: id, title: title) }
}

/// PhotoKit work that must stay off the main actor. `performChanges` runs its block on a background queue.
enum PhotoLibrary {
    struct Summary {
        var count = 0
        var cover: PHAsset?
        fileprivate(set) var newest: PHAsset?
        /// Newest first.
        fileprivate(set) var dates: [Date] = []
        fileprivate var coverRank = -1

        /// The best cover is a favourite, then a landscape photo. Screenshots come last.
        fileprivate mutating func add(_ item: Item) {
            if newest == nil { newest = item.asset }
            count += 1
            if let date = item.info.date { dates.append(date) }
            var rank = 0
            if !item.info.isScreenCapture { rank += 4 }
            if item.info.isFavourite { rank += 2 }
            if item.info.isLandscape, item.info.kind != .video { rank += 1 }
            if rank > coverRank {
                coverRank = rank
                cover = item.asset
            }
        }
    }

    struct Contents {
        /// Newest first.
        var items: [Item] = []
        var indexByID: [String: Int] = [:]
        var months: [Month: Summary] = [:]
        var categories: [Category: Summary] = [:]
        /// Items in sets that take a rule to find.
        var targets: [Scope: [String]] = [:]
    }

    static func fetch() async -> PHFetchResult<PHAsset> {
        let options = PHFetchOptions()
        options.sortDescriptors = [NSSortDescriptor(key: "creationDate", ascending: false)]
        options.includeAssetSourceTypes = .typeUserLibrary
        options.predicate = NSPredicate(
            format: "mediaType == %d || mediaType == %d",
            PHAssetMediaType.image.rawValue, PHAssetMediaType.video.rawValue)
        return PHAsset.fetchAssets(with: options)
    }

    static func contents(of result: PHFetchResult<PHAsset>) async -> Contents {
        let calendar = Calendar(identifier: .gregorian)
        let today = Self.today(calendar)
        let now = Date()
        var contents = Contents()
        contents.items.reserveCapacity(result.count)
        contents.indexByID.reserveCapacity(result.count)
        result.enumerateObjects { asset, index, _ in
            let item = Item(asset, calendar: calendar)
            contents.items.append(item)
            contents.indexByID[item.id] = index
            contents.months[item.info.month, default: Summary()].add(item)
            for scope in Target.scopes(of: item.info, now: now) {
                contents.targets[scope, default: []].append(item.id)
            }
            for category in Category.allCases where category.contains(item.info, today: today) {
                contents.categories[category, default: Summary()].add(item)
            }
        }
        let infos = contents.items.map(\.info)
        let recent = Recent.ids(in: infos, now: now)
        if !recent.isEmpty { contents.targets[.recent] = recent }
        let series = QuickSeries.ids(in: infos)
        if !series.isEmpty { contents.targets[.quickSeries] = series }
        return contents
    }

    static func today(_ calendar: Calendar = Calendar(identifier: .gregorian)) -> MediaInfo {
        let parts = calendar.dateComponents([.year, .month, .day], from: Date())
        var info = MediaInfo(id: "")
        info.month = Month(year: parts.year ?? 0, month: parts.month ?? 0)
        info.day = parts.day ?? 0
        return info
    }

    // MARK: Albums

    static func albums() async -> [Album] {
        var albums: [Album] = []
        func add(_ type: PHAssetCollectionType, _ subtype: PHAssetCollectionSubtype) {
            PHAssetCollection.fetchAssetCollections(with: type, subtype: subtype, options: nil)
                .enumerateObjects { collection, _, _ in
                    let assets = Self.assets(in: collection)
                    guard let cover = assets.firstObject else { return }
                    albums.append(Album(
                        id: collection.localIdentifier, title: collection.localizedTitle ?? "Album",
                        count: assets.count, cover: cover, isSmart: type == .smartAlbum))
                }
        }
        add(.smartAlbum, .smartAlbumSelfPortraits)
        add(.smartAlbum, .smartAlbumRAW)
        add(.album, .albumRegular)
        return albums
    }

    static func ids(inAlbum id: String) -> [String] {
        guard let album = PHAssetCollection.fetchAssetCollections(
            withLocalIdentifiers: [id], options: nil).firstObject else { return [] }
        var ids: [String] = []
        assets(in: album).enumerateObjects { asset, _, _ in ids.append(asset.localIdentifier) }
        return ids
    }

    private static func assets(in album: PHAssetCollection) -> PHFetchResult<PHAsset> {
        let options = PHFetchOptions()
        options.sortDescriptors = [NSSortDescriptor(key: "creationDate", ascending: false)]
        return PHAsset.fetchAssets(in: album, options: options)
    }

    // MARK: Bursts

    /// A burst shows up as one item. These are all of its frames.
    static func frames(of asset: PHAsset) -> [PHAsset] {
        guard asset.representsBurst, let burst = asset.burstIdentifier else { return [asset] }
        let options = PHFetchOptions()
        options.includeAllBurstAssets = true
        var frames: [PHAsset] = []
        PHAsset.fetchAssets(withBurstIdentifier: burst, options: options).enumerateObjects { frame, _, _ in
            frames.append(frame)
        }
        return frames.isEmpty ? [asset] : frames
    }

    /// Adds the hidden frames of bursts, so that nothing invisible is left behind.
    /// Frames someone picked show up as items of their own, so they are never added.
    static func withHiddenFrames(_ assets: [PHAsset]) async -> [PHAsset] {
        assets.flatMap { asset in
            frames(of: asset).filter {
                $0.localIdentifier == asset.localIdentifier || !$0.burstSelectionTypes.contains(.userPick)
            }
        }
    }

    // MARK: Changes

    /// Deletes everything in one change, so iOS asks once and it all succeeds or all fails.
    static func delete(_ ids: [String]) async throws {
        try await PHPhotoLibrary.shared().performChanges {
            PHAssetChangeRequest.deleteAssets(PHAsset.fetchAssets(withLocalIdentifiers: ids, options: nil))
        }
    }

    static func setFavourite(_ isFavourite: Bool, _ ids: [String]) async throws {
        try await PHPhotoLibrary.shared().performChanges {
            PHAsset.fetchAssets(withLocalIdentifiers: ids, options: nil).enumerateObjects { asset, _, _ in
                PHAssetChangeRequest(for: asset).isFavorite = isFavourite
            }
        }
    }
}
