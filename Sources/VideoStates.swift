import Photos
import SwiftUI

/// Which videos were made smaller already, and how much could still be saved. Worked out for the videos on
/// screen, without loading anything from iCloud.
@MainActor
final class VideoStates: ObservableObject {
    /// Another one whenever more is known.
    @Published private(set) var version = 0
    /// How many of those on screen have been looked at, or nil when that is finished.
    @Published private(set) var progress: (done: Int, total: Int)?
    /// Set by the model that owns this.
    weak var model: GalleryModel?

    /// What is known about one video. Kept between launches, because finding it out takes a while.
    private struct Known: Codable {
        /// The time of the last change. After an edit, everything may be different.
        let modified: Double
        var facts: VideoFacts
        var hasRate = false
        /// Only once someone had it looked at.
        var check: ShrinkCheck?
        /// Only in iCloud, as far as iOS told.
        var isAway = false
    }

    private var known: [String: Known] = [:]
    private var isLoaded = false
    private var isChanged = false
    private static let file = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask)[0]
        .appendingPathComponent("videos.json")

    private static func time(_ asset: PHAsset) -> Double { asset.modificationDate?.timeIntervalSince1970 ?? 0 }

    private func known(_ item: Item) -> Known? {
        known[item.id].flatMap { $0.modified == Self.time(item.asset) ? $0 : nil }
    }

    /// Nil if it isn't a video, or nobody has looked yet.
    func state(of item: Item) -> ShrinkState? {
        guard item.info.kind == .video, let model else { return nil }
        let known = known(item)
        let state = ShrinkState(
            facts: known?.facts, check: known?.check, madeFrom: model.madeFrom(item.id), hasCopy: model.hasSmallerCopy(item.id),
            isPossible: VideoLibrary.canShrink(item.asset))
        // Without its size, nothing can be said about one that wasn't made smaller here.
        return known == nil && state.kind == .compact ? nil : state
    }

    /// How much the library keeps for it.
    func bytes(of item: Item) -> Int64? { known(item)?.facts.whole }
    func isAway(_ item: Item) -> Bool { known(item)?.isAway == true }
    func facts(of item: Item) -> VideoFacts? { known(item)?.facts }
    func check(of item: Item) -> ShrinkCheck? { known(item)?.check }

    /// After a video was looked at closely.
    func setCheck(_ check: ShrinkCheck, facts: VideoFacts? = nil, for item: Item) {
        guard var entry = known(item) ?? facts.map({ Known(modified: Self.time(item.asset), facts: $0) }) else { return }
        if let facts {
            entry.facts = facts
            entry.hasRate = true
        }
        entry.check = check
        known[item.id] = entry
        isChanged = true
        version += 1
        Task {
            await load()
            save()
        }
    }

    /// First the sizes of all of them, which goes quickly and is enough to put them in order. Then the rest.
    func measure(_ items: [Item]) async {
        await load()
        let open = items.filter { $0.info.kind == .video && known($0) == nil }
        for start in stride(from: 0, to: open.count, by: 60) {
            let part = Array(open[start..<min(start + 60, open.count)])
            let sizes = await VideoLibrary.parts(of: part.map(\.asset))
            guard !Task.isCancelled else { return }
            for item in part {
                // Left out if iOS didn't tell, so that it is asked again the next time.
                guard let parts = sizes[item.id] else { continue }
                known[item.id] = Known(modified: Self.time(item.asset), facts: VideoLibrary.roughFacts(item.asset, parts, rate: nil))
                isChanged = true
            }
            if start + part.count < open.count { version += 1 }
        }
        version += 1
    }

    /// Stops early if it takes too long, and goes on from there the next time.
    func look(at items: [Item], within seconds: Double = .infinity) async {
        let end = Date().addingTimeInterval(min(seconds, 3600))
        await measure(items)
        let open = items.filter { item in
            item.info.kind == .video && VideoLibrary.canShrink(item.asset) && known(item).map { !$0.hasRate && $0.check == nil } == true
        }
        guard !open.isEmpty, !Task.isCancelled else { return save() }
        defer {
            progress = nil
            save()
        }
        for start in stride(from: 0, to: open.count, by: 24) where Date() < end {
            if open.count > 24 { progress = (start, open.count) }
            let part = Array(open[start..<min(start + 24, open.count)])
            let glances = await VideoLibrary.glances(at: part.map(\.asset), within: 8)
            guard !Task.isCancelled else { return }
            for item in part {
                switch glances[item.id] {
                case .rate(let rate):
                    known[item.id]?.facts.framesPerSecond = rate
                    known[item.id]?.hasRate = true
                    known[item.id]?.isAway = false
                case .inCloud: known[item.id]?.isAway = true
                case nil: continue
                }
                isChanged = true
            }
            version += 1
        }
    }

    private func load() async {
        guard !isLoaded else { return }
        let file = Self.file
        let old = await Task.detached { (try? JSONDecoder().decode([String: Known].self, from: Data(contentsOf: file))) ?? [:] }.value
        guard !isLoaded else { return }
        isLoaded = true
        known.merge(old) { new, _ in new }
    }

    private func save() {
        guard isChanged, isLoaded else { return }
        isChanged = false
        // Videos that left the library don't have to be remembered.
        if let model, !model.isLimited { known = known.filter { model.item($0.key) != nil } }
        let (known, file) = (self.known, Self.file)
        Task.detached(priority: .utility) { try? JSONEncoder().encode(known).write(to: file, options: .atomic) }
    }
}

extension ShrinkState {
    private var about: String { isChecked ? "" : "about " }

    /// For a tile, where there is hardly any room.
    func badge(for asset: PHAsset) -> String {
        switch kind {
        case .made: return hasCopy ? "✓ Has a smaller copy" : "✓ Made smaller"
        case .lots, .some: return "\(kind == .lots ? "Lots" : "Some"), \(isChecked ? "" : "~")\(sizeText(canSave ?? 0))"
        case .compact: return "Compact"
        case .impossible: return Self.reason(asset)
        }
    }

    func text(for asset: PHAsset) -> String {
        switch kind {
        case .made: return madeFrom.map { "Made smaller, was \(sizeText($0))" } ?? "Has a smaller copy"
        case .lots, .some: return "\(kind.title), \(about)\(sizeText(canSave ?? 0))"
        case .compact: return "Already compact"
        case .impossible: return "\(Self.reason(asset)), can't be made smaller"
        }
    }

    private static func reason(_ asset: PHAsset) -> String {
        asset.mediaSubtypes.contains(.videoHighFrameRate) ? "Slow motion" : "Spatial video"
    }
}

/// Says so in the large view. Tapping it opens the choices.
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
                let hasMore = state.kind != .impossible && (state.kind != .made || model.pair(item.id) != nil)
                Button { ShrinkView.open(item, model: model) } label: {
                    HStack(spacing: 6) {
                        if state.kind == .made { Image(systemName: "checkmark.circle.fill").foregroundColor(.kept) }
                        Text(state.text(for: item.asset)).lineLimit(1).minimumScaleFactor(0.7)
                        if hasMore { Image(systemName: "chevron.right").font(.caption2.bold()) }
                    }
                    .font(.footnote.weight(.semibold).monospacedDigit())
                    .padding(.horizontal, 14).frame(minHeight: 34)
                    .background(.black.opacity(0.6), in: Capsule())
                    .frame(minHeight: 44).contentShape(Rectangle())
                }
                .buttonStyle(CardButtonStyle())
                // Not disabled, because that would make it hard to read.
                .allowsHitTesting(hasMore)
                .accessibilityRemoveTraits(hasMore ? [] : .isButton)
                .accessibilityIdentifier("videoState")
            }
        }
        .dynamicTypeSize(...DynamicTypeSize.xxLarge)
        .task(id: item.id) { await videos.look(at: [item]) }
    }
}
