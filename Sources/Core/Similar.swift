import Foundation

/// Photos that look alike and were taken close together.
struct SimilarGroup: Codable, Equatable, Identifiable {
    /// In the order they were taken.
    let ids: [String]
    /// The one that looks best, or nil if it is too close to call.
    let best: String?
    var id: String { ids.first ?? "" }
}

enum Similar {
    /// Further apart than this, two photos are never compared.
    static let window: TimeInterval = 60

    /// Runs of photos where each was taken within the window of the one before. Only these can hold
    /// similar photos, so everything else is never even loaded. Screenshots and videos are left out,
    /// because two different chats look almost the same to a computer.
    /// Expects items sorted newest first, and returns the newest run first, each in the order it was taken.
    static func runs(in infos: [MediaInfo]) -> [[MediaInfo]] {
        var runs: [[MediaInfo]] = []
        var run: [MediaInfo] = []
        func close() {
            if run.count > 1 { runs.append(run.reversed()) }
            run = []
        }
        for info in infos where info.kind != .video && !info.isScreenCapture {
            guard let date = info.date else { continue }
            if let last = run.last?.date, abs(last.timeIntervalSince(date)) > window { close() }
            run.append(info)
        }
        close()
        return runs
    }

    /// Puts photos into groups, one after another. A photo has to resemble both the first and the latest
    /// one of a group. Otherwise a slow pan would tie the start of a scene to a completely different end.
    struct Grouper<Look> {
        private struct Open {
            var ids: [String]
            let first: Look
            var latest: Look
            var time: Date
        }

        let limit: Double
        let distance: (Look, Look) -> Double?
        private var open: [Open] = []
        private(set) var finished: [[String]] = []

        init(limit: Double, distance: @escaping (Look, Look) -> Double?) {
            self.limit = limit
            self.distance = distance
        }

        mutating func add(_ id: String, _ look: Look, at time: Date) {
            closeGroups { time.timeIntervalSince($0.time) > Similar.window }
            var nearest: (index: Int, distance: Double)?
            for (index, group) in open.enumerated() {
                guard let a = distance(group.latest, look), let b = distance(group.first, look),
                      a <= limit, b <= limit * 1.2, a < nearest?.distance ?? .infinity else { continue }
                nearest = (index, a)
            }
            if let nearest {
                open[nearest.index].ids.append(id)
                open[nearest.index].latest = look
                open[nearest.index].time = time
            } else {
                open.append(Open(ids: [id], first: look, latest: look, time: time))
            }
        }

        mutating func finish() -> [[String]] {
            closeGroups { _ in true }
            return finished
        }

        private mutating func closeGroups(_ isOver: (Open) -> Bool) {
            finished += open.filter { isOver($0) && $0.ids.count > 1 }.map(\.ids)
            open.removeAll(where: isOver)
        }
    }

    /// What can be told about how well a photo turned out.
    struct Quality: Equatable {
        /// How crisp the edges are. Only means something next to another photo of the same scene.
        var sharpness: Double
        /// The same for the largest face alone. A crisp wall behind a blurred face isn't worth much.
        var faceSharpness: Double?
        /// How many faces are large enough to matter.
        var faceCount = 0
        /// From 0 to 1, for photos with faces: open eyes, light, not blurred.
        var faces: Double?
        /// From -1 to 1, Apple's own judgement of the whole photo.
        var beauty: Double?
    }

    /// How strongly neighbouring pixels differ, as the variance of a Laplacian filter over a grey image.
    static func sharpness(_ grey: [UInt8], width: Int, height: Int) -> Double {
        guard width > 2, height > 2, grey.count >= width * height else { return 0 }
        var sum = 0.0
        var squares = 0.0
        for y in 1..<height - 1 {
            for x in 1..<width - 1 {
                let i = y * width + x
                let edge = 4 * Int(grey[i]) - Int(grey[i - 1]) - Int(grey[i + 1]) - Int(grey[i - width]) - Int(grey[i + width])
                sum += Double(edge)
                squares += Double(edge * edge)
            }
        }
        let count = Double((width - 2) * (height - 2))
        return squares / count - (sum / count) * (sum / count)
    }

    /// Picks one only if it is clearly ahead. A wrong pick costs more trust than no pick.
    static func best(of photos: [(id: String, quality: Quality)], margin: Double = 0.06) -> String? {
        guard photos.count > 1 else { return nil }
        // If most of them show the same number of faces, one where a face can't be found is blurred or turned away.
        // Judged by its background instead, it could win. Without such a majority, faces say nothing.
        let usual = Dictionary(grouping: photos, by: \.quality.faceCount).max { $0.value.count < $1.value.count }
        let isAboutFaces = usual.map { $0.key > 0 && 2 * $0.value.count > photos.count } ?? false
        let photos = isAboutFaces ? usual!.value : photos
        let onFaces = photos.compactMap(\.quality.faceSharpness)
        let sharpness = isAboutFaces && onFaces.count == photos.count ? onFaces : photos.map(\.quality.sharpness)
        let sharpest = sharpness.max() ?? 0
        guard sharpest > 0 else { return nil }
        let hasFaces = isAboutFaces && photos.allSatisfy { $0.quality.faces != nil }
        let hasBeauty = photos.allSatisfy { $0.quality.beauty != nil }
        let ranked = zip(photos, sharpness).map { photo, crispness -> (String, Double) in
            let quality = photo.quality
            var score = 0.5 * (crispness / sharpest).squareRoot()
            if hasFaces { score += 0.5 * (quality.faces ?? 0) }
            if hasBeauty { score += 0.3 * (quality.beauty ?? 0) }
            return (photo.id, score)
        }.sorted { $0.1 > $1.1 }
        return ranked[0].1 - ranked[1].1 >= margin ? ranked[0].0 : nil
    }
}
