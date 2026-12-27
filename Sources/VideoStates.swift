import Photos
import SwiftUI

/// Which videos were made smaller already, and how much could still be saved. Worked out for the videos on
/// screen, without loading anything from iCloud.
@MainActor
final class VideoStates: ObservableObject {
    /// Another one whenever more is known.
    @Published private(set) var version = 0
    /// Set by the model that owns this.
    weak var model: GalleryModel?
    private var known: [String: (modified: Date?, facts: VideoFacts?)] = [:]
    /// Reading these takes the longest, so they are kept between launches. By identifier and time of the last change.
    private var rates: [String: Double]?
    private static let file = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask)[0]
        .appendingPathComponent("frame-rates.json")
    private static func key(_ asset: PHAsset) -> String {
        "\(asset.localIdentifier) \(Int(asset.modificationDate?.timeIntervalSince1970 ?? 0))"
    }

    /// Nil if it isn't a video, or nobody has looked yet.
    func state(of item: Item) -> ShrinkState? {
        guard item.info.kind == .video, let model else { return nil }
        let facts = known[item.id].flatMap { $0.modified == item.asset.modificationDate ? $0.facts : nil }
        let state = ShrinkState(
            facts: facts, madeFrom: model.madeFrom(item.id), hasCopy: model.hasSmallerCopy(item.id),
            isPossible: VideoLibrary.canShrink(item.asset))
        // Without its size, nothing can be said about one that wasn't made smaller here.
        return facts == nil && state.kind == .nothing && state.isPossible ? nil : state
    }

    func look(at items: [Item]) async {
        let open = items.filter { item in
            guard item.info.kind == .video, VideoLibrary.canShrink(item.asset) else { return false }
            guard let old = known[item.id] else { return true }
            return old.modified != item.asset.modificationDate
        }
        guard !open.isEmpty else { return }
        if rates == nil {
            let file = Self.file
            rates = await Task.detached { (try? JSONDecoder().decode([String: Double].self, from: Data(contentsOf: file))) ?? [:] }.value
        }
        let before = rates?.count
        defer { if rates?.count != before { save() } }
        for start in stride(from: 0, to: open.count, by: 24) {
            let part = Array(open[start..<min(start + 24, open.count)])
            let assets = part.map(\.asset)
            let sizes = await VideoLibrary.parts(of: assets)
            let new = await VideoLibrary.frameRates(of: assets.filter { rates?[Self.key($0)] == nil }, within: 8)
            guard !Task.isCancelled else { return }
            for asset in assets { if let rate = new[asset.localIdentifier] { rates?[Self.key(asset)] = rate } }
            for item in part {
                known[item.id] = (item.asset.modificationDate, sizes[item.id].map {
                    VideoLibrary.roughFacts(item.asset, $0, rate: rates?[Self.key(item.asset)])
                })
            }
            version += 1
        }
    }

    private func save() {
        guard let rates else { return }
        let file = Self.file
        Task.detached(priority: .utility) { try? JSONEncoder().encode(rates).write(to: file, options: .atomic) }
    }
}

extension ShrinkState {
    /// For a tile, where there is hardly any room.
    func badge(for asset: PHAsset) -> String {
        if hasCopy { return "✓ Has a smaller copy" }
        if madeFrom != nil { return canSave.map { "✓ Smaller, \(sizeText($0)) more" } ?? "✓ Made smaller" }
        if let canSave { return "Save \(sizeText(canSave))" }
        return isPossible ? "Compact" : Self.reason(asset)
    }

    func text(for asset: PHAsset) -> String {
        if hasCopy { return "Has a smaller copy" }
        if let madeFrom {
            return "Made smaller, was \(sizeText(madeFrom))" + (canSave.map { ". About \(sizeText($0)) more possible" } ?? "")
        }
        if let canSave { return "Not made smaller yet. About \(sizeText(canSave)) to save" }
        return isPossible ? "Already compact" : "\(Self.reason(asset)), can't be made smaller"
    }

    private static func reason(_ asset: PHAsset) -> String {
        asset.mediaSubtypes.contains(.videoHighFrameRate) ? "Slow motion" : "Spatial video"
    }
}

/// Says so in the large view. Tapping it opens the choices, if there are any.
struct VideoStateButton: View {
    let item: Item
    let model: GalleryModel
    @ObservedObject var videos: VideoStates

    init(item: Item, model: GalleryModel) {
        self.item = item
        self.model = model
        videos = model.videos
    }

    var body: some View {
        ZStack {
            if let state = videos.state(of: item) {
                Button { ShrinkView.open(item, model: model) } label: {
                    HStack(spacing: 6) {
                        if state.kind == .made { Image(systemName: "checkmark.circle.fill").foregroundColor(.kept) }
                        Text(state.text(for: item.asset)).lineLimit(1).minimumScaleFactor(0.7)
                        if state.canSave != nil { Image(systemName: "chevron.right").font(.caption2.bold()) }
                    }
                    .font(.footnote.weight(.semibold).monospacedDigit())
                    .padding(.horizontal, 14).frame(minHeight: 34)
                    .background(.black.opacity(0.6), in: Capsule())
                    .frame(minHeight: 44).contentShape(Rectangle())
                }
                .buttonStyle(CardButtonStyle())
                // Not disabled, because that would make it hard to read.
                .allowsHitTesting(state.canSave != nil && !model.isQueued(item.id))
                .accessibilityRemoveTraits(state.canSave == nil ? .isButton : [])
                .accessibilityIdentifier("videoState")
            }
        }
        .dynamicTypeSize(...DynamicTypeSize.xxLarge)
        .task(id: item.id) { await videos.look(at: [item]) }
    }
}
