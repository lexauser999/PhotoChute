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

    struct Total: Equatable {
        var count = 0
        var bytes: Int64 = 0

        fileprivate mutating func add(_ size: Int64?) {
            count += 1
            bytes += size ?? 0
        }
    }

    struct Year: Equatable {
        let year: Int
        let total: Total
    }

    private(set) var groups: [Group: Total] = [:]
    private(set) var years: [Year] = []
    private(set) var months: [Month: Total] = [:]
    /// Largest first.
    private(set) var largest: [String] = []
    /// Sets that are usually worth a look.
    private(set) var targets: [Scope: Total] = [:]
    private(set) var busiestDay: (month: Month, day: Int, count: Int)?
    private(set) var longestVideo: MediaInfo?

    var totalBytes: Int64 { groups.values.reduce(0) { $0 + $1.bytes } }

    /// Months with something in them, largest first.
    var largestMonths: [(month: Month, total: Total)] {
        months.filter { $0.key != .undated && $0.value.bytes > 0 }
            .map { ($0.key, $0.value) }
            .sorted { ($0.1.bytes, $0.0) > ($1.1.bytes, $1.0) }
    }

    init(_ infos: [MediaInfo], sizes: [String: Int64], series: Set<String> = [], now: Date = Date()) {
        struct Day: Hashable { let month: Month, day: Int }
        var perYear: [Int: Total] = [:]
        var perDay: [Day: Int] = [:]
        for info in infos {
            let size = sizes[info.id]
            groups[Group(info), default: Total()].add(size)
            months[info.month, default: Total()].add(size)
            if series.contains(info.id) { targets[.quickSeries, default: Total()].add(size) }
            for scope in Target.scopes(of: info, now: now) { targets[scope, default: Total()].add(size) }
            if info.kind == .video, size ?? 0 >= Target.largeVideo { targets[.largeVideos, default: Total()].add(size) }
            if info.kind == .video {
                if info.duration > longestVideo?.duration ?? 0 { longestVideo = info }
            }
            guard info.date != nil else { continue }
            perYear[info.month.year, default: Total()].add(size)
            perDay[Day(month: info.month, day: info.day), default: 0] += 1
        }
        largest = Array(infos.filter { sizes[$0.id] != nil }.sorted { sizes[$0.id]! > sizes[$1.id]! }.prefix(5)).map(\.id)
        if let first = perYear.keys.min(), let last = perYear.keys.max() {
            // Empty years stay visible as gaps.
            years = (first...last).map { Year(year: $0, total: perYear[$0] ?? Total()) }
        }
        // The most recent one, if several days tie.
        busiestDay = perDay.max { ($0.value, $0.key.month, $0.key.day) < ($1.value, $1.key.month, $1.key.day) }
            .map { ($0.key.month, $0.key.day, $0.value) }
    }
}

/// Simple rules for finding what is probably not worth keeping.
enum Target {
    static let shortVideo = 3.0
    static let largeVideo: Int64 = 100_000_000
    /// Screenshots tend to be useful for days, not years.
    static let oldAge: TimeInterval = 365 * 86_400

    /// Everything that can be told without knowing the file size.
    static func scopes(of info: MediaInfo, now: Date) -> [Scope] {
        if info.kind == .video {
            var scopes: [Scope] = []
            if info.duration < shortVideo { scopes.append(.shortVideos) }
            if info.isScreenCapture { scopes.append(.category(.screenRecordings)) }
            return scopes
        }
        guard info.isScreenCapture, let date = info.date, now.timeIntervalSince(date) > oldAge else { return [] }
        return [.oldScreenshots]
    }
}

/// Photos taken within seconds of each other, where usually only one is worth keeping.
/// Uses the time alone. It makes no claim about what is in the pictures.
enum QuickSeries {
    static let gap: TimeInterval = 3

    /// Expects items sorted by date, in either direction.
    static func ids(in infos: [MediaInfo]) -> [String] {
        let photos = infos.filter { $0.kind != .video && !$0.isScreenCapture && $0.date != nil }
        func isClose(_ a: Int, _ b: Int) -> Bool {
            guard photos.indices.contains(a), photos.indices.contains(b),
                  let first = photos[a].date, let second = photos[b].date else { return false }
            return abs(first.timeIntervalSince(second)) <= gap
        }
        return photos.indices.filter { isClose($0, $0 - 1) || isClose($0, $0 + 1) }.map { photos[$0].id }
    }
}

/// The last week with photos in it, so there is always something recent to look at.
enum Recent {
    static let span: TimeInterval = 7 * 86_400

    /// Expects items sorted newest first. A date in the future, from a wrong clock, doesn't count as the newest.
    static func ids(in infos: [MediaInfo], now: Date) -> [String] {
        guard let newest = infos.lazy.compactMap(\.date).first(where: { $0 <= now }) else { return [] }
        return infos.lazy.filter { $0.date != nil }.prefix { $0.date! > newest.addingTimeInterval(-span) }.map(\.id)
    }

    static func isThisWeek(_ date: Date, now: Date) -> Bool { now.timeIntervalSince(date) < span }
}
