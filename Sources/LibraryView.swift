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
    @State private var items: [Item]?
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

    var body: some View {
        if isTab {
            content.page("Photos", model: model) { if items?.isEmpty == false { selectButton.font(.headline).frame(minHeight: 44) } }
        } else {
            content.toolbar {
                ToolbarItem(placement: .navigationBarTrailing) { if items?.isEmpty == false { selectButton } }
                // Behind a title there is a trash button already.
                if onPick == nil { ToolbarItem(placement: .navigationBarTrailing) { StatusButtons(model: model) } }
            }
        }
    }

    private var content: some View {
        ZStack(alignment: .bottom) {
            if let items {
                if items.isEmpty {
                    EmptyNote(icon: "photo.on.rectangle", title: "Nothing here", text: "Matching photos and videos will show up here.")
                } else {
                    GridView(
                        model: model, items: items, version: version, hasMonths: scope == .all, bottomSpace: 84,
                        isSelecting: $isSelecting, selected: $selected, scope: scope,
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
        .background(Color.canvas.ignoresSafeArea())
        .task(id: Version(library: model.version, isReversed: isDeck ? model.deck?.isReversed : nil)) {
            items = isDeck ? (model.deck?.ids ?? []).compactMap { model.item($0) } : model.items(in: scope)
            version = UUID()
        }
        .sheet(item: $sheet) { sheet in
            switch sheet {
            case .albums(let items): AlbumPicker(items: items, model: model) { toast = Toast($0) }
            case .shrink(let items): ShrinkView(items: items, model: model) { if isSelecting { endOrStart() } }
            }
        }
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
        } else if onPick == nil, !isTab {
            Button { model.review(scope) } label: {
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
