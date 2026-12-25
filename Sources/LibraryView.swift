import Photos
import SwiftUI

/// Browsing: a card per month, or every photo in one grid.
struct LibraryView: View {
    private enum Mode: String, CaseIterable { case months = "Months", all = "All" }

    @ObservedObject var model: GalleryModel
    @State private var mode = Mode.months

    var body: some View {
        NavigationStack {
            Group {
                if mode == .months { months } else { ScopeGrid(model: model, scope: .all) }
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

    private var months: some View {
        let years = Dictionary(grouping: model.months, by: \.month.year)
        return ScrollView {
            LazyVStack(alignment: .leading, spacing: 12) {
                ForEach(years.keys.sorted(by: >), id: \.self) { year in
                    Text(year == 0 ? "No date" : String(year)).font(.title.bold()).padding(.top, 12)
                    ForEach(years[year] ?? []) { item in
                        NavigationLink(value: Scope.month(item.month)) {
                            CoverCard(asset: item.cover, title: item.month.name, count: item.total, pixels: 1200)
                                .frame(height: 190)
                        }
                        .buttonStyle(CardButtonStyle())
                        .accessibilityIdentifier("monthCard")
                    }
                }
            }
            .padding(.horizontal, 16)
            .padding(.bottom, 24)
        }
        .background(Color.canvas.ignoresSafeArea())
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
        ScopeGrid(model: model, scope: scope)
            .navigationTitle(scope.title)
            .navigationBarTitleDisplayMode(.inline)
    }
}

/// The grid with selection and a way into reviewing.
struct ScopeGrid: View {
    @ObservedObject var model: GalleryModel
    let scope: Scope
    /// Given when the order is already decided, as in an open deck.
    var ids: [String]?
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
        .task(id: model.version) { items = ids?.compactMap { model.item($0) } ?? model.items(in: scope) }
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
    let model: GalleryModel
    let scope: Scope
    var ids: [String]?
    let current: String?
    let onPick: (Item) -> Void
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            ScopeGrid(model: model, scope: scope, ids: ids, focus: current) {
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
