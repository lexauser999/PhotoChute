import Foundation

enum Decision { case keep, chute }

/// What the app knows about one photo or video, without touching PhotoKit.
struct MediaInfo: Hashable {
    enum Kind { case photo, livePhoto, video }

    let id: String
    var date: Date?
    var month: Month = .undated
    var day = 0
    var kind = Kind.photo
    var duration: Double = 0
    var isFavourite = false
    /// A screenshot, or a screen recording if it is a video.
    var isScreenCapture = false
    var isPortrait = false
    var isPanorama = false
    var isBurst = false
    var isLandscape = false
}

enum Category: String, CaseIterable, Identifiable {
    case favourites, videos, screenshots, livePhotos
    case screenRecordings, portraits, panoramas, bursts
    case onThisDay, photos

    var id: String { rawValue }

    func contains(_ info: MediaInfo, today: MediaInfo) -> Bool {
        switch self {
        case .favourites: return info.isFavourite
        case .videos: return info.kind == .video
        case .screenshots: return info.isScreenCapture && info.kind != .video
        case .livePhotos: return info.kind == .livePhoto
        case .screenRecordings: return info.isScreenCapture && info.kind == .video
        case .portraits: return info.isPortrait
        case .panoramas: return info.isPanorama
        case .bursts: return info.isBurst
        case .onThisDay:
            return info.day == today.day && info.month.month == today.month.month && info.month.year < today.month.year
        case .photos: return info.kind == .photo && !info.isScreenCapture
        }
    }
}

/// Narrows down a set, such as only the videos of a month.
enum MediaFilter: String, CaseIterable, Identifiable {
    case all, open, videos, photos, livePhotos, screenshots
    var id: String { rawValue }

    func contains(_ info: MediaInfo, isDone: Bool) -> Bool {
        switch self {
        case .all: return true
        case .open: return !isDone
        case .videos: return info.kind == .video
        case .photos: return info.kind == .photo && !info.isScreenCapture
        case .livePhotos: return info.kind == .livePhoto
        case .screenshots: return info.kind != .video && info.isScreenCapture
        }
    }
}

/// A part of the library that can be browsed or reviewed.
enum Scope: Hashable {
    case all, random, longestVideos
    /// The newest photos, a week's worth.
    case recent
    /// Everything, largest file first.
    case largest
    case oldScreenshots, shortVideos, largeVideos
    /// One group of photos that look alike.
    case similar
    case year(Int)
    case day(Month, Int)
    case month(Month)
    case category(Category)
    case album(id: String, title: String)
}
