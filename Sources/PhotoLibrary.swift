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
    let cover: PHAsset?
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
                    let cover = assets.firstObject
                    // An empty album is still somewhere to put things.
                    guard cover != nil || type == .album else { return }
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

    /// Someone's own albums that hold all of these items.
    static func albums(holding items: [String]) async -> Set<String> {
        var common: Set<String>?
        let assets = PHAsset.fetchAssets(withLocalIdentifiers: items, options: nil)
        assets.enumerateObjects { asset, _, stop in
            var ids: Set<String> = []
            PHAssetCollection.fetchAssetCollectionsContaining(asset, with: .album, options: nil)
                .enumerateObjects { album, _, _ in ids.insert(album.localIdentifier) }
            common = common?.intersection(ids) ?? ids
            if common?.isEmpty == true { stop.pointee = true }
        }
        return common ?? []
    }

    /// Changes one album. Taking something out of it never deletes anything.
    static func setInAlbum(_ isIn: Bool, _ items: [String], album id: String) async throws {
        try await PHPhotoLibrary.shared().performChanges {
            guard let album = PHAssetCollection.fetchAssetCollections(withLocalIdentifiers: [id], options: nil).firstObject,
                  let request = PHAssetCollectionChangeRequest(for: album) else { return }
            let assets = PHAsset.fetchAssets(withLocalIdentifiers: items, options: nil)
            if isIn { request.addAssets(assets) } else { request.removeAssets(assets) }
        }
    }

    static func makeAlbum(_ title: String, with items: [String]) async throws {
        try await PHPhotoLibrary.shared().performChanges {
            PHAssetCollectionChangeRequest.creationRequestForAssetCollection(withTitle: title)
                .addAssets(PHAsset.fetchAssets(withLocalIdentifiers: items, options: nil))
        }
    }

    static func ids(inAlbum id: String) -> [String] {
        guard let album = PHAssetCollection.fetchAssetCollections(
            withLocalIdentifiers: [id], options: nil).firstObject else { return [] }
        var ids: [String] = []
        assets(in: album).enumerateObjects { asset, _, _ in ids.append(asset.localIdentifier) }
        return ids
    }

    /// How many of these someone has put into an album of their own.
    static func count(ofItemsInAlbums ids: Set<String>) async -> Int {
        guard !ids.isEmpty else { return 0 }
        var found: Set<String> = []
        PHAssetCollection.fetchAssetCollections(with: .album, subtype: .albumRegular, options: nil)
            .enumerateObjects { album, _, stop in
                PHAsset.fetchAssets(in: album, options: nil).enumerateObjects { asset, _, _ in
                    if ids.contains(asset.localIdentifier) { found.insert(asset.localIdentifier) }
                }
                if found.count == ids.count { stop.pointee = true }
            }
        return found.count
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
        var frames: [PHAsset] = []
        PHAsset.fetchAssets(withBurstIdentifier: burst, options: allFrames).enumerateObjects { frame, _, _ in
            frames.append(frame)
        }
        return frames.isEmpty ? [asset] : frames
    }

    /// Adds the hidden frames of bursts, so that nothing invisible is left behind.
    /// Frames someone picked in Photos show up as items of their own, so they are never added.
    /// If frames were picked here, every other one is in the trash by itself, so nothing is added either.
    static func withHiddenFrames(_ assets: [PHAsset], picked: [String: [String]]) async -> [PHAsset] {
        var seen = Set(assets.map(\.localIdentifier))
        return assets.flatMap { asset -> [PHAsset] in
            if let burst = asset.burstIdentifier, picked[burst] != nil { return [asset] }
            return [asset] + frames(of: asset).filter {
                !$0.burstSelectionTypes.contains(.userPick) && seen.insert($0.localIdentifier).inserted
            }
        }
    }

    /// Single frames of bursts, which aren't part of the library's own list.
    static func items(_ ids: [String]) async -> [Item] {
        guard !ids.isEmpty else { return [] }
        let calendar = Calendar(identifier: .gregorian)
        var items: [Item] = []
        PHAsset.fetchAssets(withLocalIdentifiers: ids, options: allFrames).enumerateObjects { asset, _, _ in
            items.append(Item(asset, calendar: calendar))
        }
        return items
    }

    private static var allFrames: PHFetchOptions {
        let options = PHFetchOptions()
        options.includeAllBurstAssets = true
        return options
    }

    /// Which of these exist, also if they are hidden in Photos or inside a burst.
    static func existing(_ ids: some Collection<String>) async -> Set<String> {
        guard !ids.isEmpty else { return [] }
        let options = allFrames
        options.includeHiddenAssets = true
        var found: Set<String> = []
        PHAsset.fetchAssets(withLocalIdentifiers: Array(ids), options: options)
            .enumerateObjects { asset, _, _ in found.insert(asset.localIdentifier) }
        return found
    }

    // MARK: Changes

    /// Deletes everything in one change, so iOS asks once and it all succeeds or all fails.
    static func delete(_ ids: [String]) async throws {
        try await PHPhotoLibrary.shared().performChanges {
            PHAssetChangeRequest.deleteAssets(PHAsset.fetchAssets(withLocalIdentifiers: ids, options: allFrames))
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
