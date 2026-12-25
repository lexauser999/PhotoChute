import Foundation

struct LibraryStats {
    enum Group: String, CaseIterable, Identifiable {
        case videos = "Videos", photos = "Photos", livePhotos = "Live Photos", screenshots = "Screenshots"
        var id: String { rawValue }

        var category: Category {
            switch self {
            case .videos: return .videos
            case .photos: return .photos
            case .livePhotos: return .livePhotos
            case .screenshots: return .screenshots
            }
        }

        init(_ info: MediaInfo) {
            if info.kind == .video { self = .videos }
            else if info.isScreenCapture { self = .screenshots }
            else if info.kind == .livePhoto { self = .livePhotos }
            else { self = .photos }
        }
    }

    private(set) var counts: [Group: Int] = [:]
    private(set) var bytes: [Group: Int64] = [:]
    private(set) var years: [(year: Int, count: Int)] = []
    /// Largest first.
    private(set) var largestVideos: [(id: String, bytes: Int64)] = []

    var totalBytes: Int64 { bytes.values.reduce(0, +) }

    init(_ infos: [MediaInfo], sizes: [String: Int64]) {
        var perYear: [Int: Int] = [:]
        var videos: [(id: String, bytes: Int64)] = []
        for info in infos {
            let group = Group(info)
            counts[group, default: 0] += 1
            if info.month != .undated { perYear[info.month.year, default: 0] += 1 }
            guard let size = sizes[info.id] else { continue }
            bytes[group, default: 0] += size
            if group == .videos { videos.append((info.id, size)) }
        }
        largestVideos = Array(videos.sorted { $0.bytes > $1.bytes }.prefix(5))
        if let first = perYear.keys.min(), let last = perYear.keys.max() {
            // Empty years stay visible as gaps.
            years = (first...last).map { ($0, perYear[$0] ?? 0) }
        }
    }
}
