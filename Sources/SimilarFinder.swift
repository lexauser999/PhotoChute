import Photos
import UIKit
import Vision

/// Finds photos that look alike among those taken close together. Everything happens on the phone.
@MainActor
final class SimilarFinder: ObservableObject {
    /// The newest first.
    @Published private(set) var groups: [SimilarGroup] = []
    @Published private(set) var progress: (done: Int, total: Int)?
    /// Waits for the iPhone to cool down.
    @Published private(set) var isPaused = false
    /// Photos that couldn't be looked at, mostly because they are only in iCloud.
    @Published private(set) var unread = 0
    /// iOS stopped handing over photos, so looking for more would only take forever.
    @Published private(set) var isStuck = false

    /// Set by the model that owns this.
    weak var model: GalleryModel?
    private var task: Task<Void, Never>?
    private var version: Int?
    private let scanner = SimilarScanner()

    var hasFinished: Bool { version != nil }

    /// Does nothing if the library hasn't changed since the last time. Known photos aren't looked at again.
    func start() {
        guard let model, task == nil, version != model.version else { return }
        let current = model.version
        let infos = model.items.map(\.info)
        task = Task(priority: .utility) {
            let runs = await Task.detached(priority: .utility) { Similar.runs(in: infos) }.value
            let total = runs.reduce(0) { $0 + $1.count }
            // Groups from the last time stay in view while they are being checked.
            let isFirst = groups.isEmpty
            var found: [SimilarGroup] = []
            var done = 0
            var missing = 0
            var shown = Date()
            progress = (0, total)
            isStuck = false
            for run in runs {
                await waitUntilCool()
                guard let result = try? await scanner.groups(in: run.compactMap { model.item($0.id)?.asset }) else {
                    isStuck = true
                    break
                }
                found += result.groups.reversed()
                missing += result.unread
                done += run.count
                if Date().timeIntervalSince(shown) > 0.5 {
                    shown = Date()
                    progress = (done, total)
                    if isFirst { groups = found }
                }
            }
            await scanner.store(isComplete: !isStuck)
            // What the last time found is better than a part of it.
            if !isStuck || isFirst { groups = found }
            unread = missing
            progress = nil
            task = nil
            guard !isStuck else { return }
            version = current
            // Something may have been added in the meantime.
            if model.version != current { start() }
        }
    }

    /// Looks once more at what couldn't be read, without waiting for another day.
    func retry() {
        guard task == nil else { return }
        Task {
            await scanner.forgetUnread()
            version = nil
            start()
        }
    }

    private func waitUntilCool() async {
        while [.serious, .critical].contains(ProcessInfo.processInfo.thermalState) {
            isPaused = true
            try? await Task.sleep(nanoseconds: 3_000_000_000)
        }
        if isPaused { isPaused = false }
    }
}

/// Does the looking, one photo at a time and away from the screen.
private actor SimilarScanner {
    /// Loading and comparing make their caller wait, so they have a thread of their own. See `Aside`.
    private let queue = DispatchSerialQueue(label: "similar", qos: .utility)
    nonisolated var unownedExecutor: UnownedSerialExecutor { queue.asUnownedSerialExecutor() }

    /// Results by photos and their dates of change, so only new or edited ones are looked at again.
    private var known: [String: Known] = [:]
    private var used: Set<String> = []
    /// If a photo couldn't be read, it is tried again another day. With thousands of them in iCloud, trying on every
    /// visit would only cost battery.
    private struct Known: Codable {
        let groups: [SimilarGroup]
        var unread = 0
        var time = Date()
        var isFresh: Bool { unread == 0 || abs(time.timeIntervalSinceNow) < 86_400 }
    }
    typealias Result = (groups: [SimilarGroup], unread: Int)
    private var isLoaded = false
    private var unsaved = 0
    private let url = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask)[0]
        .appendingPathComponent("similar.json")
    /// Raised whenever the rules below change.
    private static let edition = 3
    /// Others use 0.30 to 0.40 for this kind of comparison. Apple gives no number.
    private static let limit = 0.35

    /// Fails only if iOS doesn't answer. Then nothing is noted down, so these photos are looked at again.
    func groups(in assets: [PHAsset]) async throws -> Result {
        if !isLoaded {
            isLoaded = true
            known = (try? JSONDecoder().decode([String: Known].self, from: Data(contentsOf: url))) ?? [:]
        }
        guard assets.count > 1 else { return ([], 0) }
        let key = Self.key(assets)
        used.insert(key)
        if let old = known[key], old.isFresh { return (old.groups, old.unread) }

        var grouper = Similar.Grouper<VNFeaturePrintObservation>(limit: Self.limit) { a, b in
            var distance: Float = 0
            return (try? a.computeDistance(&distance, to: b)).map { Double(distance) }
        }
        var unread = 0
        for asset in assets {
            guard let date = asset.creationDate, let image = try await picture(of: asset, side: 300),
                  let print = autoreleasepool(invoking: { Self.print(of: image) }) else {
                unread += 1
                continue
            }
            grouper.add(asset.localIdentifier, print, at: date)
        }
        let byID = Dictionary(assets.map { ($0.localIdentifier, $0) }, uniquingKeysWith: { first, _ in first })
        var groups: [SimilarGroup] = []
        for ids in grouper.finish() {
            groups.append(SimilarGroup(ids: ids, best: try await best(of: ids.compactMap { byID[$0] })))
        }
        groups.sort { (byID[$0.id]?.creationDate ?? .distantPast) < (byID[$1.id]?.creationDate ?? .distantPast) }
        known[key] = Known(groups: groups, unread: unread)
        unsaved += 1
        if unsaved >= 200 { write() }
        return (groups, unread)
    }

    func forgetUnread() { known = known.filter { $0.value.unread == 0 } }

    /// After everything was looked at, this drops what belongs to photos that are gone.
    func store(isComplete: Bool) {
        guard isLoaded, unsaved > 0 || isComplete && used.count < known.count else { return }
        if isComplete { known = known.filter { used.contains($0.key) } }
        used = []
        write()
    }

    private func write() {
        unsaved = 0
        try? JSONEncoder().encode(known).write(to: url, options: .atomic)
    }

    /// The same on every launch, which Swift's own hash values are not.
    private static func key(_ assets: [PHAsset]) -> String {
        var hash: UInt64 = 0xcbf2_9ce4_8422_2325
        func add(_ text: String) { for byte in text.utf8 { hash = (hash ^ UInt64(byte)) &* 0x100_0000_01b3 } }
        for asset in assets { add("\(asset.localIdentifier)@\(asset.modificationDate?.timeIntervalSince1970 ?? 0);") }
        return "\(edition)-\(assets.count)-\(hash)"
    }

    // MARK: One photo

    /// Whatever is on the phone. Nothing is downloaded for this.
    private func picture(of asset: PHAsset, side: CGFloat) async throws -> UIImage? {
        let options = PHImageRequestOptions()
        options.isNetworkAccessAllowed = false
        options.deliveryMode = .highQualityFormat
        options.resizeMode = .fast
        return try await PictureRequest.picture(of: asset, side: side, options: options)
    }

    private static func handler(for image: UIImage) -> VNImageRequestHandler? {
        guard let bitmap = image.cgImage else { return nil }
        let way: CGImagePropertyOrientation
        switch image.imageOrientation {
        case .up: way = .up
        case .down: way = .down
        case .left: way = .left
        case .right: way = .right
        case .upMirrored: way = .upMirrored
        case .downMirrored: way = .downMirrored
        case .leftMirrored: way = .leftMirrored
        case .rightMirrored: way = .rightMirrored
        @unknown default: way = .up
        }
        return VNImageRequestHandler(cgImage: bitmap, orientation: way)
    }

    /// The simulator has none of the chips that Vision prefers.
    private static func prepare(_ request: VNRequest) {
        #if targetEnvironment(simulator)
        let cpu = MLComputeDevice.allComputeDevices.first { if case .cpu = $0 { return true } else { return false } }
        if let cpu { request.setComputeDevice(cpu, for: .main) }
        #endif
    }

    /// Describes what is in the picture, so that two of them can be compared.
    private static func print(of image: UIImage) -> VNFeaturePrintObservation? {
        guard let handler = handler(for: image) else { return nil }
        let request = VNGenerateImageFeaturePrintRequest()
        // Fixed, because results of different revisions can't be compared.
        request.revision = VNGenerateImageFeaturePrintRequestRevision2
        request.imageCropAndScaleOption = .scaleFill
        prepare(request)
        try? handler.perform([request])
        return request.results?.first
    }

    /// Only for photos that are on the phone in good quality. A small preview would look sharp whatever it shows.
    private func best(of assets: [PHAsset]) async throws -> String? {
        var photos: [(id: String, quality: Similar.Quality)] = []
        for asset in assets {
            guard let image = try await picture(of: asset, side: 1400) else { return nil }
            let result: Similar.Quality? = autoreleasepool {
                let wanted = min(1400, max(asset.pixelWidth, asset.pixelHeight))
                guard let bitmap = image.cgImage,
                      Double(max(bitmap.width, bitmap.height)) >= 0.7 * Double(wanted) else { return nil }
                let faces = VNDetectFaceCaptureQualityRequest()
                let beauty = VNCalculateImageAestheticsScoresRequest()
                Self.prepare(faces)
                Self.prepare(beauty)
                // One by one, since one that fails would take the other with it.
                try? Self.handler(for: image)?.perform([faces])
                try? Self.handler(for: image)?.perform([beauty])
                // People far behind come and go from one photo to the next.
                let near = (faces.results ?? []).filter { $0.boundingBox.width * $0.boundingBox.height >= 0.015 }
                let marks = near.compactMap { $0.faceCaptureQuality.map(Double.init) }
                let largest = near.map(\.boundingBox).max { $0.width * $0.height < $1.width * $1.height }
                return Similar.Quality(
                    sharpness: Self.sharpness(of: bitmap, side: 512),
                    faceSharpness: image.imageOrientation == .up ? largest.flatMap { Self.face(in: bitmap, at: $0) } : nil,
                    faceCount: near.count,
                    faces: marks.min(),
                    beauty: beauty.results?.first.map { Double($0.overallScore) })
            }
            guard let result else { return nil }
            photos.append((asset.localIdentifier, result))
        }
        return Similar.best(of: photos)
    }

    /// Nil if the face is too small to tell.
    private static func face(in image: CGImage, at place: CGRect) -> Double? {
        // Vision counts from the bottom, pictures from the top.
        let (width, height) = (CGFloat(image.width), CGFloat(image.height))
        let rect = CGRect(x: place.minX * width, y: (1 - place.maxY) * height, width: place.width * width, height: place.height * height)
        guard rect.width >= 60, rect.height >= 60, let part = image.cropping(to: rect) else { return nil }
        return sharpness(of: part, side: 200)
    }

    private static func sharpness(of image: CGImage, side: Double) -> Double {
        let scale = side / Double(max(image.width, image.height))
        let width = max(1, Int(Double(image.width) * scale)), height = max(1, Int(Double(image.height) * scale))
        var grey = [UInt8](repeating: 0, count: width * height)
        let isDrawn = grey.withUnsafeMutableBytes { bytes -> Bool in
            guard let context = CGContext(
                data: bytes.baseAddress, width: width, height: height, bitsPerComponent: 8, bytesPerRow: width,
                space: CGColorSpaceCreateDeviceGray(), bitmapInfo: CGImageAlphaInfo.none.rawValue) else { return false }
            context.interpolationQuality = .high
            context.draw(image, in: CGRect(x: 0, y: 0, width: width, height: height))
            return true
        }
        return isDrawn ? Similar.sharpness(grey, width: width, height: height) : 0
    }
}
