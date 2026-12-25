import Photos
import SwiftUI

/// Browsing: every photo in one grid, or by category and album. Months are on Review.
struct LibraryView: View {
    private enum Mode: String, CaseIterable { case all = "All", albums = "Albums" }

    let model: GalleryModel
    @ObservedObject var feed: LibraryFeed
    @State private var mode = Mode.all

    var body: some View {
        NavigationStack {
            Group {
                if mode == .all { ScopeGrid(model: model, feed: model.feed, scope: .all) } else { AlbumsList(model: model, feed: feed) }
            }
            .navigationTitle("Library")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .principal) {
                    Picker("View", selection: $mode) {
                        ForEach(Mode.allCases, id: \.self) { Text($0.rawValue) }
                    }
                    .pickerStyle(.segmented)
                    .frame(width: 180)
                }
                ToolbarItem(placement: .navigationBarTrailing) { ChuteButton(model: model) }
            }
            .navigationDestination(for: Scope.self) { ScopeView(model: model, scope: $0) }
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
            .overlay { LinearGradient(colors: [.clear, .black.opacity(0.7)], startPoint: .center, endPoint: .bottom) }
            .overlay(alignment: .bottomLeading) {
                VStack(alignment: .leading, spacing: 2) {
                    Text(title).font(.headline).lineLimit(2)
                    Text(itemCount(count)).font(.subheadline.monospacedDigit()).opacity(0.85)
                }
                .multilineTextAlignment(.leading)
                .foregroundColor(.white)
                .padding(14)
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
        ScopeGrid(model: model, feed: model.feed, scope: scope)
            .navigationTitle(scope.title)
            .navigationBarTitleDisplayMode(.inline)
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
    @State private var items: [Item]?
    @State private var isSelecting = false
    @State private var selected: Set<String> = []

    var body: some View {
        ZStack(alignment: .bottom) {
            if let items {
                if items.isEmpty {
                    EmptyNote(icon: "photo.on.rectangle", title: "Nothing here", text: "Matching photos and videos will show up here.")
                } else {
                    GridView(
                        model: model, items: items, hasMonths: scope == .all, bottomSpace: 84,
                        isSelecting: $isSelecting, selected: $selected, scope: scope,
                        focus: focus, onPick: onPick
                    )
                    .ignoresSafeArea()
                    bar(items)
                }
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(Color.canvas.ignoresSafeArea())
        .task(id: Version(library: model.version, isReversed: isDeck ? model.deck?.isReversed : nil)) {
            items = isDeck ? (model.deck?.ids ?? []).compactMap { model.item($0) } : model.items(in: scope)
        }
        .toolbar {
            ToolbarItem(placement: scope == .all && onPick == nil ? .navigationBarLeading : .navigationBarTrailing) {
                Button(isSelecting ? "Done" : "Select") { endOrStart() }
                    .accessibilityIdentifier("select")
            }
            if scope != .all || onPick != nil {
                ToolbarItem(placement: .navigationBarTrailing) { ChuteButton(model: model) }
            }
        }
    }

    private struct Version: Equatable {
        let library: Int
        let isReversed: Bool?
    }

    private func endOrStart() {
        isSelecting.toggle()
        selected = []
    }

    @ViewBuilder private func bar(_ items: [Item]) -> some View {
        if isSelecting {
            let chosen = items.filter { selected.contains($0.id) }
            HStack(spacing: 8) {
                Text(chosen.isEmpty ? "Tap or slide to select" : "\(chosen.count.formatted()) selected")
                    .font(.subheadline.weight(.semibold).monospacedDigit())
                    .lineLimit(1).minimumScaleFactor(0.8)
                    .frame(maxWidth: .infinity, alignment: .leading)
                ShareButton(items: { chosen }) {
                    Image(systemName: "square.and.arrow.up").frame(width: 44, height: 44)
                }
                Button { model.setFavourite(true, for: chosen); endOrStart() } label: {
                    Image(systemName: "heart").frame(width: 44, height: 44)
                }
                .accessibilityLabel("Favourite")
                Button { model.setQueued(true, for: chosen); endOrStart() } label: {
                    Label("Chute", systemImage: "tray.and.arrow.down.fill")
                        .font(.headline).lineLimit(1).fixedSize()
                        .foregroundColor(.black).padding(.horizontal, 16).frame(minHeight: 44)
                }
                .buttonStyle(TileButtonStyle(fill: .queued, radius: 22))
                .accessibilityIdentifier("chuteSelected")
            }
            .disabled(chosen.isEmpty)
            .foregroundColor(.white)
            .padding(.leading, 18)
            .padding(8)
            .background(.ultraThinMaterial, in: Capsule())
            .padding(12)
        } else if onPick == nil {
            Button { model.review(scope) } label: {
                Label("Review \(itemCount(items.count))", systemImage: "rectangle.stack.fill")
                    .font(.headline.monospacedDigit()).foregroundColor(.black)
                    .padding(.horizontal, 24).frame(minHeight: 52)
            }
            .buttonStyle(TileButtonStyle(fill: .white, radius: 26))
            .shadow(color: .black.opacity(0.4), radius: 12, y: 4)
            .padding(.bottom, 16)
            .accessibilityIdentifier("reviewThese")
        }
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
                if isDeck, let deck = model.deck {
                    ToolbarItem(placement: .cancellationAction) {
                        Menu {
                            Button { model.startOver(); dismiss() } label: {
                                Label("Start Over", systemImage: "arrow.counterclockwise")
                            }
                            Button { model.reverseDeck() } label: {
                                Label("Reverse Order", systemImage: "arrow.up.arrow.down")
                            }
                        } label: { Image(systemName: "ellipsis") }
                            .accessibilityLabel("Options")
                            .accessibilityValue(deck.isReversed ? "Reversed" : "")
                            .accessibilityIdentifier("deckOptions")
                    }
                }
            }
        }
        .preferredColorScheme(.dark)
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
