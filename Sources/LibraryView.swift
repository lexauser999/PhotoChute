import Photos
import SwiftUI

/// Every photo in one grid. Months are on Review.
struct PhotosView: View {
    let model: GalleryModel

    var body: some View {
        NavigationStack {
            ScopeGrid(model: model, feed: model.feed, scope: .all, isTab: true)
        }
    }
}

/// A photo with a name on it.
struct CoverCard: View {
    let asset: PHAsset?
    let title: String
    let count: Int
    var pixels: CGFloat = 600

    var body: some View {
        ThumbnailView(asset: asset, pixels: pixels)
            .shadedForText()
            .overlay(alignment: .bottomLeading) {
                VStack(alignment: .leading, spacing: 2) {
                    Text(title).font(.headline).lineLimit(2)
                    Text(itemCount(count)).font(.subheadline.monospacedDigit())
                }
                .multilineTextAlignment(.leading)
                .foregroundColor(.white)
                .padding(14)
                .dynamicTypeSize(...DynamicTypeSize.accessibility1)
            }
            .clipShape(RoundedRectangle(cornerRadius: 20, style: .continuous))
            .accessibilityElement(children: .combine)
    }
}

/// One month, category or album as its own screen.
struct ScopeView: View {
    let model: GalleryModel
    let scope: Scope

    var body: some View {
        if scope == .similar {
            SimilarView(model: model)
        } else {
            ScopeGrid(model: model, feed: model.feed, scope: scope)
                .navigationTitle(scope.title)
                .navigationBarTitleDisplayMode(.inline)
        }
    }
}

/// The grid with selection and a way into reviewing.
struct ScopeGrid: View {
    let model: GalleryModel
    @ObservedObject var feed: LibraryFeed
    let scope: Scope
    /// Shows the open deck, in its own order.
    var isDeck = false
    var focus: String?
    /// Turns the grid into a way to go somewhere, without its own review button.
    var onPick: ((Item) -> Void)?
    /// Looks like the other tabs. There, tapping an item is the way into reviewing.
    var isTab = false
    /// Everything, and what the choice at the top leaves of it.
    @State private var all: [Item]?
    @State private var items: [Item]?
    @State private var part = MediaFilter.all
    /// For videos, the choice is about their size instead.
    @State private var kind: ShrinkState.Kind?
    @State private var choices: [MediaFilter] = []
    @ObservedObject private var videos: VideoStates
    @State private var toast: Toast?
    @State private var sheet: Sheet?
    @State private var isSelecting = false
    @State private var selected: Set<String> = []
    /// Changes with the items, so the grid doesn't have to compare them.
    @State private var version = UUID()

    private enum Sheet: Identifiable {
        case albums([Item]), shrink([Item])
        var id: Int { if case .albums = self { return 0 } else { return 1 } }
    }

    init(
        model: GalleryModel, feed: LibraryFeed, scope: Scope, isDeck: Bool = false, focus: String? = nil, isTab: Bool = false,
        onPick: ((Item) -> Void)? = nil
    ) {
        self.model = model
        self.feed = feed
        self.scope = scope
        self.isDeck = isDeck
        self.focus = focus
        self.isTab = isTab
        self.onPick = onPick
        videos = model.videos
    }

    var body: some View {
        if isTab {
            content.page("Photos", model: model) { if all?.isEmpty == false { selectButton.font(.headline).frame(minHeight: 44) } }
        } else {
            content.toolbar {
                ToolbarItem(placement: .navigationBarTrailing) { if all?.isEmpty == false { selectButton } }
                // Behind a title there is a trash button already.
                if onPick == nil { ToolbarItem(placement: .navigationBarTrailing) { StatusButtons(model: model) } }
            }
        }
    }

    private var content: some View {
        ZStack(alignment: .bottom) {
            if let items {
                if items.isEmpty, all?.isEmpty == false {
                    EmptyNote(icon: "line.3.horizontal.decrease", title: "None of these", text: "Choose something else above.")
                } else if items.isEmpty {
                    EmptyNote(icon: "photo.on.rectangle", title: "Nothing here", text: "Matching photos and videos will show up here.")
                } else {
                    GridView(
                        model: model, items: items, version: version, hasMonths: scope == .all, topSpace: hasChips ? 52 : 0,
                        bottomSpace: 84, videoVersion: scope.isAboutSize ? videos.version : 0,
                        isSelecting: $isSelecting, selected: $selected, scope: scope, part: part,
                        focus: focus, onPick: onPick
                    )
                    .ignoresSafeArea(edges: isTab ? [.bottom, .horizontal] : .all)
                    VStack(spacing: 0) {
                        ToastView(toast: $toast).padding(.bottom, 12)
                        bar(items)
                    }
                }
            } else {
                ProgressView().tint(.white).frame(maxHeight: .infinity)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .overlay(alignment: .top) { if hasChips { chips } }
        .background(Color.canvas.ignoresSafeArea())
        .task(id: Version(library: model.version, isReversed: isDeck ? model.deck?.isReversed : nil)) {
            let found = isDeck ? (model.deck?.all ?? []).compactMap { model.item($0) } : model.items(in: scope)
            all = found
            // Only what tells some of them apart.
            choices = isTab || scope.isAboutSize ? [] : MediaFilter.allCases.filter { filter in
                if filter == .open { return true }
                let count = found.reduce(0) { $0 + (filter.contains($1.info, isDone: false) ? 1 : 0) }
                return filter == .all || (count > 0 && count < found.count)
            }
            if !choices.contains(part) { part = .all }
            narrow()
            if scope.isAboutSize { await videos.look(at: found) }
        }
        .onChange(of: part) { _, _ in narrow() }
        .onChange(of: kind) { _, _ in narrow() }
        .onChange(of: videos.version) { _, _ in if kind != nil { narrow() } }
        .onChange(of: model.decisions) { _, _ in if part == .open || kind != nil { narrow() } }
        .sheet(item: $sheet) { sheet in
            switch sheet {
            case .albums(let items): AlbumPicker(items: items, model: model) { toast = Toast($0) }
            case .shrink(let items): ShrinkView(items: items, model: model) { if isSelecting { endOrStart() } }
            }
        }
    }

    private var hasChips: Bool { all?.isEmpty == false && (scope.isAboutSize || !choices.isEmpty) }

    private func narrow() {
        items = all?.filter { item in
            if let kind { return videos.state(of: item)?.kind == kind }
            return part.contains(item.info, isDone: model.isDone(item.id))
        }
        version = UUID()
        // What can't be seen any more must not go along with the rest.
        if !selected.isEmpty { selected.formIntersection(items?.map(\.id) ?? []) }
    }

    private var chips: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 8) {
                if scope.isAboutSize {
                    Chip(text: "All", isOn: kind == nil) { kind = nil }
                    ForEach(ShrinkState.Kind.allCases, id: \.self) { choice in
                        Chip(text: choice.title, isOn: kind == choice) { kind = choice }
                            .accessibilityIdentifier("filter-\(choice.rawValue)")
                    }
                } else {
                    ForEach(choices) { choice in
                        Chip(text: choice.title, isOn: part == choice) { part = choice }
                            .accessibilityIdentifier("filter-\(choice.rawValue)")
                    }
                }
            }
            .padding(.horizontal, 12)
        }
        .dynamicTypeSize(...DynamicTypeSize.xLarge)
        .frame(height: 52)
        .background(Color.canvas.opacity(0.92))
    }

    private var selectButton: some View {
        Button(isSelecting ? "Done" : "Select") { endOrStart() }
            .accessibilityIdentifier("select")
    }

    private struct Version: Equatable {
        let library: Int
        let isReversed: Bool?
    }

    private func endOrStart() {
        isSelecting.toggle()
        selected = []
    }

    /// In the order they are shown.
    private func chosen(_ items: [Item]) -> [Item] { items.filter { selected.contains($0.id) } }

    @ViewBuilder private func bar(_ items: [Item]) -> some View {
        if isSelecting {
            HStack(spacing: 4) {
                if selected.isEmpty {
                    Button { selected = Set(items.map(\.id)) } label: {
                        Text("Select all").font(.headline).padding(.horizontal, 10).frame(minHeight: 44).contentShape(Rectangle())
                    }
                    .accessibilityIdentifier("selectAll")
                    Spacer()
                    Text("Tap to select").font(.subheadline).foregroundColor(.white.opacity(0.75)).padding(.trailing, 14)
                } else {
                    Text("\(selected.count.formatted()) selected")
                        .font(.subheadline.weight(.semibold).monospacedDigit())
                        .lineLimit(1).minimumScaleFactor(0.7)
                        .frame(maxWidth: .infinity, alignment: .leading)
                    actions(items)
                    Button { trash(chosen(items)) } label: {
                        Label("Trash", systemImage: "trash.fill")
                            .font(.headline).lineLimit(1).fixedSize()
                            .foregroundColor(.white).padding(.horizontal, 16).frame(minHeight: 44)
                    }
                    .buttonStyle(TileButtonStyle(fill: .deletion, radius: 22))
                    .accessibilityIdentifier("chuteSelected")
                }
            }
            .dynamicTypeSize(...DynamicTypeSize.xLarge)
            .foregroundColor(.white)
            .padding(.leading, 12)
            .padding(8)
            .background(.ultraThinMaterial, in: Capsule())
            .padding(12)
        } else if onPick == nil, !isTab, !items.isEmpty {
            // As shown, because a mix would come out differently the second time.
            Button {
                if part == .all, kind == nil { model.review(scope) } else { model.review(scope, part: part, ids: items.map(\.id)) }
            } label: {
                Label("Review \(itemCount(items.count))", systemImage: "hand.draw.fill")
                    .font(.headline.monospacedDigit()).foregroundColor(.black)
                    .padding(.horizontal, 24).frame(minHeight: 52)
            }
            .buttonStyle(TileButtonStyle(fill: .white, radius: 26))
            .shadow(color: .black.opacity(0.4), radius: 12, y: 4)
            .padding(.bottom, 16)
            .accessibilityIdentifier("reviewThese")
        }
    }

    @ViewBuilder private func actions(_ items: [Item]) -> some View {
        Button { sheet = .albums(chosen(items)) } label: {
            Image(systemName: "rectangle.stack.badge.plus").frame(width: 44, height: 44).contentShape(Rectangle())
        }
        .accessibilityLabel("Add to album")
        .accessibilityIdentifier("albumSelected")
        Menu {
            Button { let items = chosen(items); Task { await share(items) } } label: {
                Label("Share", systemImage: "square.and.arrow.up")
            }
            Button { model.setFavourite(true, for: chosen(items)); endOrStart() } label: {
                Label("Favourite", systemImage: "heart")
            }
            let videos = chosen(items).filter { $0.info.kind == .video }
            if !videos.isEmpty {
                Button { sheet = .shrink(videos) } label: {
                    Label(videos.count == 1 ? "Make Video Smaller" : "Make \(videos.count.formatted()) Videos Smaller",
                          systemImage: "arrow.down.right.and.arrow.up.left")
                }
            }
            let live = chosen(items).filter { $0.info.kind == .livePhoto }
            if !live.isEmpty {
                Button { sheet = .shrink(live) } label: {
                    Label(live.count == 1 ? "Keep Only the Photo" : "Keep Only the Photo of \(live.count.formatted())",
                          systemImage: "livephoto.slash")
                }
            }
            Button { selected = Set(items.map(\.id)) } label: { Label("Select All", systemImage: "checklist") }
        } label: { Image(systemName: "ellipsis").frame(width: 44, height: 44).contentShape(Rectangle()) }
            .accessibilityLabel("More")
            .accessibilityIdentifier("selectionMore")
    }

    private func trash(_ items: [Item]) {
        let moved = model.setQueued(true, for: items)
        endOrStart()
        guard !moved.changes.isEmpty else { return }
        toast = Toast("\(itemCount(moved.changes.count)) moved to the trash") { model.takeBack(moved) }
    }
}

/// The gallery behind a title: tap an item to go to it.
struct JumpSheet: View {
    @ObservedObject var model: GalleryModel
    let scope: Scope
    var isDeck = false
    let current: String?
    let onPick: (Item) -> Void
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            ScopeGrid(model: model, feed: model.feed, scope: scope, isDeck: isDeck, focus: current) {
                onPick($0)
                dismiss()
            }
            .navigationTitle(scope.title)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button { dismiss() } label: { Image(systemName: "xmark") }
                        .accessibilityLabel("Close")
                        .accessibilityIdentifier("closeJump")
                }
            }
        }
        .preferredColorScheme(.dark)
        .appFont()
        // This one is on screen, even when the deck covers the tabs.
        .onAppear { model.feed.isPaused = false }
        .onDisappear { model.feed.isPaused = model.deck != nil }
    }
}

/// A title that opens its gallery.
struct JumpTitle: View {
    let text: String

    var body: some View {
        HStack(spacing: 5) {
            Text(text).lineLimit(1).minimumScaleFactor(0.7)
            Image(systemName: "chevron.down").font(.caption2.bold()).opacity(0.7)
        }
        .font(.headline)
    }
}
