import Photos
import SwiftUI

/// Several photos of the same moment: look at them one after another and pick the ones to keep.
/// Used for bursts and for photos that look alike.
struct CompareView: View {
    let title: String
    let items: [Item]
    /// The one that looks best, if that is clear.
    let best: String?
    let onDone: (Set<String>) -> Void
    /// Only for photos that the app put together itself.
    var onNotSimilar: (() -> Void)?

    @StateObject private var state: ViewerState
    @State private var kept: Set<String>
    @Environment(\.scenePhase) private var scenePhase
    @Environment(\.dismiss) private var dismiss

    init(
        title: String, items: [Item], kept: Set<String> = [], best: String? = nil,
        onNotSimilar: (() -> Void)? = nil, onDone: @escaping (Set<String>) -> Void
    ) {
        self.title = title
        self.items = items
        self.best = best
        self.onNotSimilar = onNotSimilar
        self.onDone = onDone
        let byID = Dictionary(items.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        _kept = State(initialValue: kept)
        _state = StateObject(wrappedValue: ViewerState(
            ids: items.map(\.id), index: items.firstIndex { $0.id == best } ?? 0) { byID[$0] })
    }

    var body: some View {
        let isKept = kept.contains(state.id)
        VStack(spacing: 12) {
            header
            Pager(state: state)
                .overlay(alignment: .top) {
                    if state.id == best {
                        Label("Looks best", systemImage: "star.fill").font(.subheadline.weight(.semibold))
                            .padding(.horizontal, 14).frame(minHeight: 34)
                            .background(.black.opacity(0.7), in: Capsule())
                            .padding(.top, 10)
                            .allowsHitTesting(false)
                    }
                }
            strip
            VStack(spacing: 10) {
                Button { toggle() } label: {
                    Label(isKept ? "Keeping this one" : "Keep this one", systemImage: isKept ? "checkmark.circle.fill" : "circle")
                        .font(.headline).foregroundColor(isKept ? .kept : .white)
                        .frame(maxWidth: .infinity, minHeight: 50)
                }
                .buttonStyle(TileButtonStyle())
                .accessibilityIdentifier("keepThis")
                Button { finish() } label: {
                    Text(doneText).font(.headline.monospacedDigit()).foregroundColor(.black)
                        .lineLimit(1).minimumScaleFactor(0.7)
                        .frame(maxWidth: .infinity, minHeight: 52)
                }
                .buttonStyle(TileButtonStyle(fill: .white))
                // Throwing all of them away is what the trash button is for.
                .disabled(kept.isEmpty)
                .accessibilityIdentifier("finishCompare")
            }
            .padding(.horizontal, 16)
            .padding(.bottom, 8)
        }
        .foregroundColor(.white)
        .background(Color.canvas.ignoresSafeArea())
        .preferredColorScheme(.dark)
        .appFont()
        .dynamicTypeSize(...DynamicTypeSize.accessibility1)
        .onAppear { state.close = { dismiss() } }
        .onDisappear { state.media.stop() }
        .onChange(of: scenePhase) { _, phase in state.media.pause(phase != .active, for: .background) }
    }

    private var doneText: String {
        let rest = items.count - kept.count
        if kept.isEmpty { return "Pick what to keep" }
        return rest == 0 ? "Keep all \(kept.count.formatted())" : "Keep \(kept.count.formatted()), trash \(rest.formatted())"
    }

    private var header: some View {
        ZStack {
            VStack(spacing: 1) {
                Text(title).font(.headline).lineLimit(1)
                Text("\((state.index + 1).formatted()) of \(items.count.formatted())")
                    .font(.subheadline.monospacedDigit()).foregroundColor(.subdued)
            }
            .accessibilityElement(children: .combine)
            .accessibilityAddTraits(.isHeader)
            .padding(.horizontal, 60)
            HStack {
                Button { dismiss() } label: {
                    Image(systemName: "xmark").font(.headline).frame(width: 44, height: 44).contentShape(Rectangle())
                }
                .accessibilityLabel("Close")
                .accessibilityIdentifier("closeCompare")
                Spacer()
                if let onNotSimilar {
                    Menu {
                        Button { onNotSimilar(); dismiss() } label: { Label("Not Similar", systemImage: "rectangle.on.rectangle.slash") }
                    } label: { Image(systemName: "ellipsis").font(.headline).frame(width: 44, height: 44).contentShape(Rectangle()) }
                        .accessibilityLabel("More")
                        .accessibilityIdentifier("compareMore")
                }
            }
        }
        .padding(.horizontal, 12)
        .padding(.top, 6)
    }

    private var strip: some View {
        ScrollViewReader { reader in
            ScrollView(.horizontal, showsIndicators: false) {
                LazyHStack(spacing: 6) {
                    ForEach(Array(items.enumerated()), id: \.element.id) { index, item in
                        Button { state.go(index) } label: { thumbnail(item, isCurrent: index == state.index) }
                            .buttonStyle(CardButtonStyle())
                            .id(item.id)
                            .accessibilityLabel("Photo \(index + 1)")
                            .accessibilityValue([
                                item.id == best ? "looks best" : nil, kept.contains(item.id) ? "keeping" : nil,
                            ].compactMap { $0 }.joined(separator: ", "))
                            .accessibilityIdentifier("frame")
                    }
                }
                .padding(.horizontal, 16)
            }
            .frame(height: 70)
            .onChange(of: state.index) { _, index in
                withAnimation(.easeOut(duration: 0.2)) { reader.scrollTo(items[index].id, anchor: .center) }
            }
        }
    }

    private func thumbnail(_ item: Item, isCurrent: Bool) -> some View {
        ThumbnailView(asset: item.asset, pixels: 200)
            .frame(width: 52, height: 70)
            .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
            .overlay {
                RoundedRectangle(cornerRadius: 10, style: .continuous)
                    .strokeBorder(.white, lineWidth: isCurrent ? 3 : 0)
            }
            .overlay(alignment: .topLeading) {
                if item.id == best { Image(systemName: "star.fill").font(.caption2).shadow(radius: 2).padding(6) }
            }
            .overlay(alignment: .bottomTrailing) {
                if kept.contains(item.id) {
                    Image(systemName: "checkmark.circle.fill").symbolRenderingMode(.palette)
                        .foregroundStyle(Color.ink, Color.kept).padding(5)
                }
            }
    }

    private func toggle() {
        Haptics.tick()
        if kept.remove(state.id) == nil { kept.insert(state.id) }
    }

    private func finish() {
        onDone(kept)
        dismiss()
    }
}

/// All frames of one burst.
struct BurstView: View {
    let item: Item
    let model: GalleryModel
    var onDone: (String) -> Void = { _ in }
    @State private var frames: [Item]?

    var body: some View {
        ZStack {
            Color.canvas.ignoresSafeArea()
            if let frames {
                CompareView(title: "Burst", items: frames, kept: Set(model.pickedFrames(in: item.asset.burstIdentifier) ?? [])) { kept in
                    guard let burst = item.asset.burstIdentifier else { return }
                    model.pick(kept, from: frames.map(\.asset), in: burst)
                    let rest = frames.count - kept.count
                    onDone(rest == 0 ? "All frames kept" : "\(kept.count.formatted()) kept, \(rest.formatted()) in the trash")
                }
            } else {
                ProgressView().tint(.white)
            }
        }
        .preferredColorScheme(.dark)
        .task {
            let asset = item.asset
            let calendar = Calendar(identifier: .gregorian)
            frames = await Task.detached { PhotoLibrary.frames(of: asset) }.value
                .sorted { ($0.creationDate ?? .distantPast, $0.localIdentifier) < ($1.creationDate ?? .distantPast, $1.localIdentifier) }
                .map { Item($0, calendar: calendar) }
        }
    }
}

/// Photos that look alike, group by group.
struct SimilarView: View {
    @ObservedObject var model: GalleryModel
    @ObservedObject private var finder: SimilarFinder
    @State private var open: Group?
    @State private var toast: Toast?

    /// What is left of a group after leaving out the trash.
    private struct Group: Identifiable {
        let items: [Item]
        let best: String?
        var id: String { items.first?.id ?? "" }
        var ids: [String] { items.map(\.id) }
    }

    init(model: GalleryModel) {
        self.model = model
        finder = model.similar
    }

    private var groups: [Group] {
        finder.groups.compactMap { group in
            let items = group.ids.filter { !model.isQueued($0) }.compactMap { model.item($0) }
            guard items.count > 1, !model.isNotSimilar(items.map(\.id)) else { return nil }
            return Group(items: items, best: items.contains { $0.id == group.best } ? group.best : nil)
        }
    }

    var body: some View {
        let groups = self.groups
        ScrollView {
            LazyVStack(alignment: .leading, spacing: 14) {
                if let progress = finder.progress {
                    VStack(alignment: .leading, spacing: 8) {
                        Text(finder.isPaused
                            ? "Paused until your iPhone has cooled down"
                            : "Comparing \(progress.done.formatted()) of \(progress.total.formatted()) photos")
                            .font(.subheadline.monospacedDigit()).foregroundColor(.subdued)
                        ProgressLine(done: Double(progress.done) / Double(max(1, progress.total)))
                    }
                    .padding(.vertical, 4)
                    .accessibilityElement(children: .combine)
                    .accessibilityIdentifier("similarProgress")
                }
                if !groups.isEmpty {
                    Text("Taken within a minute of each other. A star marks the one that looks best, where that is clear. You decide what stays.")
                        .font(.footnote).foregroundColor(.subdued)
                } else if finder.hasFinished {
                    EmptyNote(
                        icon: "checkmark.circle.fill", title: "No similar photos",
                        text: "Photos that look alike and were taken within a minute show up here.", color: .kept)
                }
                ForEach(groups) { row($0) }
            }
            .padding(16)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(Color.canvas.ignoresSafeArea())
        .navigationTitle("Similar photos")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar { ToolbarItem(placement: .navigationBarTrailing) { StatusButtons(model: model) } }
        .overlay(alignment: .bottom) { ToastView(toast: $toast).padding(.bottom, 16) }
        .task(id: model.version) { finder.start() }
        .fullScreenCover(item: $open) { compare($0) }
    }

    private func row(_ group: Group) -> some View {
        Button { open = group } label: {
            VStack(alignment: .leading, spacing: 12) {
                HStack {
                    Text("\(group.items.count.formatted()) photos").font(.headline)
                    Spacer()
                    Text(group.items[0].moment).font(.subheadline).foregroundColor(.subdued)
                    Image(systemName: "chevron.right").font(.footnote.bold()).foregroundColor(.subdued)
                }
                .monospacedDigit()
                HStack(spacing: 6) {
                    ForEach(group.items.prefix(4)) { item in
                        ThumbnailView(asset: item.asset, pixels: 300)
                            .frame(maxWidth: .infinity).frame(height: 110)
                            .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
                            .overlay(alignment: .topLeading) {
                                if item.id == group.best { Image(systemName: "star.fill").font(.footnote).shadow(radius: 2).padding(8) }
                            }
                    }
                }
            }
            .foregroundColor(.white)
            .padding(14)
            .background(Color.surface, in: RoundedRectangle(cornerRadius: 22, style: .continuous))
        }
        .buttonStyle(CardButtonStyle())
        .contextMenu {
            Button { setApart(group) } label: { Label("Not Similar", systemImage: "rectangle.on.rectangle.slash") }
        }
        .accessibilityElement(children: .combine)
        .accessibilityIdentifier("similarGroup")
    }

    private func compare(_ group: Group) -> some View {
        CompareView(
            title: "Similar photos", items: group.items,
            // A favourite was chosen before, so it starts out as kept.
            kept: Set(group.items.filter { model.isFavourite($0) }.map(\.id)), best: group.best,
            onNotSimilar: { setApart(group) }
        ) { kept in
            let moved = model.setQueued(true, for: group.items.filter { !kept.contains($0.id) })
            model.markSeen(kept)
            // Those that stay were chosen on purpose, so they don't come up again.
            let rest = group.items.filter { kept.contains($0.id) }.map(\.id)
            if rest.count > 1 { model.setNotSimilar(true, rest) }
            toast = Toast(moved.isEmpty ? "All kept" : "\(itemCount(moved.count)) moved to the trash") {
                model.takeBack(moved)
                model.setNotSimilar(false, rest)
            }
        }
    }

    private func setApart(_ group: Group) {
        model.setNotSimilar(true, group.ids)
        toast = Toast("Won't be shown together again") { model.setNotSimilar(false, group.ids) }
    }
}
