import Photos

/// Approximate file sizes. PhotoKit has no documented way to read them before iOS 27,
/// so a missing size always means "unknown", never zero.
actor SizeIndex {
    static let shared = SizeIndex()

    /// Asking for sizes makes its caller wait, so it has a thread of its own. See `Aside`.
    private let queue = DispatchSerialQueue(label: "sizes", qos: .userInitiated)
    nonisolated var unownedExecutor: UnownedSerialExecutor { queue.asUnownedSerialExecutor() }

    private struct Entry: Codable {
        let modified: Double
        let bytes: Int64
    }

    private var cache: [String: Entry] = [:]
    private var isLoaded = false
    /// New sizes that aren't on disk yet.
    private var unsaved = 0
    private let url = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask)[0]
        .appendingPathComponent("sizes.plist")

    /// Reports what is known so far while it works. Results are cached, so a cancelled scan can resume.
    func sizes(
        of assets: [PHAsset], progress: (@Sendable (_ done: Int, _ sizes: [String: Int64]) -> Void)? = nil
    ) async -> [String: Int64] {
        loadOnce()
        var sizes: [String: Int64] = [:]
        for (index, asset) in assets.enumerated() {
            if index % 250 == 249 {
                if Task.isCancelled { break }
                if index % 2000 == 1999 { progress?(index, sizes) }
                // Kept as it goes, so an interrupted scan of a large library can resume.
                if unsaved > 0, index % 5000 == 4999 { store() }
                await Task.yield()
            }
            let id = asset.localIdentifier
            let modified = asset.modificationDate?.timeIntervalSince1970 ?? 0
            if let known = cache[id], known.modified == modified {
                sizes[id] = known.bytes
                continue
            }
            let bytes: Int64? = autoreleasepool {
                let known = PHAssetResource.assetResources(for: asset).compactMap(Self.bytes(of:))
                return known.isEmpty ? nil : known.reduce(0, +)
            }
            guard let bytes else { continue }
            cache[id] = Entry(modified: modified, bytes: bytes)
            sizes[id] = bytes
            unsaved += 1
        }
        // Single items come in with every swipe, and writing means writing all of them.
        if unsaved >= 200 || (unsaved > 0 && assets.count > 1) { store() }
        return sizes
    }

    static func bytes(of resource: PHAssetResource) -> Int64? {
        // `dataSize` is the documented name on newer systems. Checked first, because asking
        // for a missing key would crash.
        for key in ["dataSize", "fileSize"] where resource.responds(to: NSSelectorFromString(key)) {
            if let bytes = (resource.value(forKey: key) as? NSNumber)?.int64Value, bytes > 0 { return bytes }
        }
        return nil
    }

    private func loadOnce() {
        guard !isLoaded else { return }
        isLoaded = true
        if let data = try? Data(contentsOf: url),
           let saved = try? PropertyListDecoder().decode([String: Entry].self, from: data) {
            cache = saved
        }
    }

    private func store() {
        unsaved = 0
        let encoder = PropertyListEncoder()
        encoder.outputFormat = .binary
        try? encoder.encode(cache).write(to: url, options: .atomic)
    }
}
