import AVFoundation
import Photos
import SwiftUI

/// Makes one video smaller: loads it, encodes it again, saves the result and queues the original.
@MainActor
final class ShrinkJob: ObservableObject {
    enum Phase: Equatable {
        case loading(Double?)
        case choosing(VideoFacts, [ShrinkPlan])
        case working(Double)
        case saving
        case done(before: Int64, after: Int64)
        case failed(String)
    }

    @Published private(set) var phase = Phase.loading(nil)
    let item: Item
    private let model: GalleryModel
    private var movie: AVURLAsset?
    private var request: PHImageRequestID?
    private var task: Task<Void, Never>?

    init(item: Item, model: GalleryModel) {
        self.item = item
        self.model = model
    }

    func start() {
        guard task == nil, movie == nil else { return }
        let subtypes = item.asset.mediaSubtypes
        if subtypes.contains(.videoHighFrameRate) || subtypes.contains(.videoCinematic) {
            phase = .failed("Slow motion and cinematic videos would lose their effect, so they can't be made smaller here.")
            return
        }
        task = Task {
            guard let movie = await load() else {
                if !Task.isCancelled { phase = .failed("The video couldn't be loaded. Check your connection and try again.") }
                return
            }
            do {
                let bytes = try movie.url.resourceValues(forKeys: [.fileSizeKey]).fileSize ?? 0
                let facts = try await VideoShrinker.facts(of: movie, bytes: Int64(bytes))
                self.movie = movie
                phase = .choosing(facts, ShrinkPlan.all(for: facts))
            } catch VideoShrinker.Failure.stereo {
                phase = .failed("Spatial videos would lose their depth, so they can't be made smaller here.")
            } catch {
                phase = .failed("This video can't be read. \(error.localizedDescription)")
            }
        }
    }

    /// Edits are included. The file is only read, never changed.
    private func load() async -> AVURLAsset? {
        let options = PHVideoRequestOptions()
        options.version = .current
        options.deliveryMode = .highQualityFormat
        options.isNetworkAccessAllowed = true
        options.progressHandler = { [weak self] value, _, _, _ in
            DispatchQueue.main.async {
                if let self, case .loading = self.phase { self.phase = .loading(value) }
            }
        }
        return await withCheckedContinuation { done in
            request = PHImageManager.default().requestAVAsset(forVideo: item.asset, options: options) { asset, _, _ in
                done.resume(returning: asset as? AVURLAsset)
            }
        }
    }

    func shrink(_ facts: VideoFacts, _ plan: ShrinkPlan) {
        guard let movie, case .choosing = phase else { return }
        phase = .working(0)
        // The screen going dark would stop the work.
        UIApplication.shared.isIdleTimerDisabled = true
        let background = UIApplication.shared.beginBackgroundTask { [weak self] in self?.task?.cancel() }
        task = Task {
            defer {
                UIApplication.shared.isIdleTimerDisabled = false
                UIApplication.shared.endBackgroundTask(background)
            }
            do {
                let asset = item.asset
                let name = await Task.detached { VideoLibrary.name(of: asset) }.value
                guard let type = VideoLibrary.type(of: name) else {
                    phase = .failed("This kind of file can't be made smaller without changing its type.")
                    return
                }
                let file = try VideoLibrary.temporaryFile(name)
                defer { try? FileManager.default.removeItem(at: file.deletingLastPathComponent()) }
                try await VideoShrinker.shrink(
                    movie, facts: facts, plan: plan, to: file, type: type, date: asset.creationDate
                ) { value in
                    DispatchQueue.main.async { [weak self] in
                        // In steps, so the screen isn't redrawn for every frame of the video.
                        if let self, case .working(let old) = self.phase, value - old >= 0.01 { self.phase = .working(value) }
                    }
                }
                let after = Int64(try file.resourceValues(forKeys: [.fileSizeKey]).fileSize ?? 0)
                try Task.checkCancellation()
                phase = .saving
                try await VideoLibrary.save(file, named: name, like: asset, isFavourite: model.isFavourite(item))
                model.setQueued(true, for: [item])
                phase = .done(before: facts.bytes, after: after)
                Haptics.success()
            } catch is CancellationError {
                phase = .failed("Stopped. Nothing was changed.")
            } catch VideoShrinker.Failure.notSmaller {
                phase = .failed("The result wouldn't be smaller, so nothing was changed.")
            } catch {
                phase = .failed("Nothing was changed. \(error.localizedDescription)")
            }
        }
    }

    func cancel() {
        task?.cancel()
        if let request { PHImageManager.default().cancelImageRequest(request) }
    }
}

/// PhotoKit side of making a video smaller. Its change block runs on a background queue.
enum VideoLibrary {
    static func name(of asset: PHAsset) -> String {
        PHAssetResource.assetResources(for: asset).first { $0.type == .video }?.originalFilename ?? "Video.MOV"
    }

    /// The same type as before, so the name stays true.
    static func type(of name: String) -> AVFileType? {
        switch (name as NSString).pathExtension.lowercased() {
        case "mov", "qt": return .mov
        case "mp4": return .mp4
        case "m4v": return .m4v
        default: return nil
        }
    }

    static func temporaryFile(_ name: String) throws -> URL {
        let folder = ShareExport.folder.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        return folder.appendingPathComponent("video").appendingPathExtension((name as NSString).pathExtension)
    }

    /// iOS can't replace a video in place, so this adds a new one with the same details, in the same albums.
    static func save(_ file: URL, named name: String, like asset: PHAsset, isFavourite: Bool) async throws {
        let albums = PHAssetCollection.fetchAssetCollectionsContaining(asset, with: .album, options: nil)
        try await PHPhotoLibrary.shared().performChanges {
            let request = PHAssetCreationRequest.forAsset()
            let options = PHAssetResourceCreationOptions()
            options.originalFilename = name
            options.shouldMoveFile = true
            request.addResource(with: .video, fileURL: file, options: options)
            request.creationDate = asset.creationDate
            request.location = asset.location
            request.isFavorite = isFavourite
            guard let new = request.placeholderForCreatedAsset else { return }
            albums.enumerateObjects { album, _, _ in
                if album.assetCollectionSubtype == .albumRegular, album.canPerform(.addContent) {
                    PHAssetCollectionChangeRequest(for: album)?.addAssets([new] as NSArray)
                }
            }
        }
    }
}

struct ShrinkView: View {
    @StateObject private var job: ShrinkJob
    @Environment(\.dismiss) private var dismiss

    init(item: Item, model: GalleryModel) {
        _job = StateObject(wrappedValue: ShrinkJob(item: item, model: model))
    }

    /// For places that aren't SwiftUI.
    @MainActor static func open(_ item: Item, model: GalleryModel) {
        Presenter.front?.present(UIHostingController(rootView: ShrinkView(item: item, model: model)), animated: true)
    }

    private var isBusy: Bool {
        switch job.phase {
        case .working, .saving: return true
        default: return false
        }
    }

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(spacing: 20) {
                    HStack(spacing: 14) {
                        ThumbnailView(asset: job.item.asset, pixels: 240)
                            .frame(width: 64, height: 64)
                            .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
                        VStack(alignment: .leading, spacing: 3) {
                            Text(job.item.moment).font(.headline)
                            Text(subtitle).font(.subheadline.monospacedDigit()).foregroundColor(.subdued)
                        }
                        Spacer(minLength: 0)
                    }
                    content
                }
                .padding(20)
            }
            .background(Color.canvas.ignoresSafeArea())
            .foregroundColor(.white)
            .navigationTitle("Make Smaller")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    if case .working = job.phase {
                        Button("Stop") { job.cancel() }
                    } else {
                        Button("Close") { dismiss() }.disabled(isBusy).accessibilityIdentifier("closeShrink")
                    }
                }
            }
        }
        .preferredColorScheme(.dark)
        .presentationDetents([.large])
        .interactiveDismissDisabled(isBusy)
        .onAppear { job.start() }
        .onDisappear { job.cancel() }
    }

    private var subtitle: String {
        let length = durationText(job.item.info.duration)
        if case .choosing(let facts, _) = job.phase { return "\(length)  ·  \(sizeText(facts.bytes))" }
        return length
    }

    @ViewBuilder private var content: some View {
        switch job.phase {
        case .loading(let value):
            waiting(value == nil ? "Reading the video" : "Loading from iCloud", value)
        case .choosing(let facts, let plans):
            if plans.isEmpty {
                note("This video is already compact", "Making it smaller would visibly harm it.", icon: "checkmark.circle.fill")
            } else {
                VStack(spacing: 10) { ForEach(plans) { row(facts, $0) } }
                Text("Date, time, place, file name, file type, albums and favourite stay the same. The original goes into the chute, so both take up space until you empty it.")
                    .font(.footnote).foregroundColor(.subdued)
            }
        case .working(let value):
            waiting("Keep the app open", value)
        case .saving:
            waiting("Saving", nil)
        case .done(let before, let after):
            note("\(sizeText(before)) is now \(sizeText(after))",
                 "The smaller video is in your library. Compare them if you like, then empty the chute to delete the original.",
                 icon: "checkmark.circle.fill")
                .accessibilityIdentifier("shrinkDone")
        case .failed(let text):
            note("Not made smaller", text, icon: "exclamationmark.circle")
        }
    }

    private func row(_ facts: VideoFacts, _ plan: ShrinkPlan) -> some View {
        let title: String
        switch plan.level {
        case .light: title = "High quality"
        case .balanced: title = "Balanced"
        case .strong: title = "Smallest"
        }
        let size = plan.width == facts.width ? "Same resolution" : "\(min(plan.width, plan.height))p"
        let saved = 1 - Double(plan.bytes) / Double(max(1, facts.bytes))
        return Button { job.shrink(facts, plan) } label: {
            HStack {
                VStack(alignment: .leading, spacing: 3) {
                    Text(title).font(.headline)
                    Text(size).font(.subheadline).foregroundColor(.subdued)
                }
                Spacer()
                VStack(alignment: .trailing, spacing: 3) {
                    Text("About \(sizeText(plan.bytes))").font(.headline)
                    Text("\(saved.formatted(.percent.precision(.fractionLength(0)))) smaller")
                        .font(.subheadline).foregroundColor(.subdued)
                }
            }
            .monospacedDigit()
            .padding(.horizontal, 18)
            .frame(maxWidth: .infinity, minHeight: 72)
        }
        .buttonStyle(TileButtonStyle())
        .accessibilityElement(children: .combine)
        .accessibilityIdentifier("shrink-\(plan.level.rawValue)")
    }

    private func waiting(_ text: String, _ value: Double?) -> some View {
        VStack(spacing: 14) {
            if let value {
                Text(value.formatted(.percent.precision(.fractionLength(0)))).font(.largeTitle.bold().monospacedDigit())
                ProgressLine(done: value, height: 6)
            } else {
                ProgressView().tint(.white)
            }
            Text(text).foregroundColor(.subdued)
        }
        .frame(maxWidth: .infinity, minHeight: 180)
    }

    private func note(_ title: String, _ text: String, icon: String) -> some View {
        VStack(spacing: 12) {
            Image(systemName: icon).font(.system(size: 48)).foregroundColor(icon.hasPrefix("check") ? .kept : .subdued)
            Text(title).font(.title2.bold())
            Text(text).foregroundColor(.subdued)
        }
        .multilineTextAlignment(.center)
        .frame(maxWidth: .infinity, minHeight: 220)
        .accessibilityElement(children: .combine)
    }
}
