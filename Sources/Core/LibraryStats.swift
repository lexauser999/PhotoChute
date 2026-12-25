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
    /// Items per hour of the day, 0 to 23.
    private(set) var hours = Array(repeating: 0, count: 24)
    /// Items per weekday, Sunday first.
    private(set) var weekdays = Array(repeating: 0, count: 7)
    /// Largest first.
    private(set) var largest: [String] = []
    private(set) var series = Total()
    private(set) var oldScreenshots = Total()
    private(set) var busiestDay: (month: Month, day: Int, count: Int)?
    private(set) var oldest: MediaInfo?
    private(set) var longestVideo: MediaInfo?
    private(set) var favourites = 0
    private(set) var videoSeconds = 0.0

    var totalBytes: Int64 { groups.values.reduce(0) { $0 + $1.bytes } }

    /// Months with something in them, largest first.
    var largestMonths: [(month: Month, total: Total)] {
        months.filter { $0.key != .undated && $0.value.bytes > 0 }
            .map { ($0.key, $0.value) }
            .sorted { ($0.1.bytes, $0.0) > ($1.1.bytes, $1.0) }
    }

    /// Averaged over months in which anything was taken.
    var perActiveMonth: Int {
        let dated = months.filter { $0.key != .undated }
        guard !dated.isEmpty else { return 0 }
        return Int((Double(dated.values.reduce(0) { $0 + $1.count }) / Double(dated.count)).rounded())
    }

    init(_ infos: [MediaInfo], sizes: [String: Int64], series ids: Set<String> = [], now: Date = Date()) {
        struct Day: Hashable { let month: Month, day: Int }
        var perYear: [Int: Total] = [:]
        var perDay: [Day: Int] = [:]
        for info in infos {
            let size = sizes[info.id]
            groups[Group(info), default: Total()].add(size)
            months[info.month, default: Total()].add(size)
            if ids.contains(info.id) { series.add(size) }
            if Screenshots.isOld(info, now: now) { oldScreenshots.add(size) }
            if info.isFavourite { favourites += 1 }
            if info.kind == .video {
                videoSeconds += info.duration
                if info.duration > longestVideo?.duration ?? 0 { longestVideo = info }
            }
            guard let date = info.date else { continue }
            perYear[info.month.year, default: Total()].add(size)
            perDay[Day(month: info.month, day: info.day), default: 0] += 1
            if hours.indices.contains(info.hour) { hours[info.hour] += 1 }
            if weekdays.indices.contains(info.weekday - 1) { weekdays[info.weekday - 1] += 1 }
            if date < oldest?.date ?? .distantFuture { oldest = info }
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

/// Screenshots tend to be useful for days, not years.
enum Screenshots {
    static func isOld(_ info: MediaInfo, now: Date) -> Bool {
        guard info.isScreenCapture, info.kind != .video, let date = info.date else { return false }
        return now.timeIntervalSince(date) > 365 * 86_400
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
