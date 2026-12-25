import SwiftUI

struct AlbumsView: View {
    @ObservedObject var model: GalleryModel

    private let columns = [GridItem(.flexible(), spacing: 12), GridItem(.flexible(), spacing: 12)]
    private let featured: [Category] = [.favourites, .videos, .screenshots, .livePhotos]
    private let others: [Category] = [.screenRecordings, .portraits, .panoramas, .bursts]

    var body: some View {
        let smart = model.albums.filter(\.isSmart)
        let own = model.albums.filter { !$0.isSmart }
        // Favourites always shows, so that it can be found. Other empty categories are left out.
        let main = featured.filter { $0 == .favourites || model.summary(of: $0) != nil }
        let types = others.filter { model.summary(of: $0) != nil }
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 12) {
                    LazyVGrid(columns: columns, spacing: 12) {
                        ForEach(main) { category in
                            let summary = model.summary(of: category)
                            NavigationLink(value: Scope.category(category)) {
                                CoverCard(asset: summary?.cover, title: category.title, count: summary?.count ?? 0)
                                    .overlay(alignment: .topLeading) {
                                        Image(systemName: category.icon).font(.headline).padding(14)
                                    }
                                    .frame(height: 140)
                            }
                            .buttonStyle(CardButtonStyle())
                            .accessibilityIdentifier("category-\(category.rawValue)")
                        }
                    }
                    if !types.isEmpty || !smart.isEmpty {
                        heading("Media types")
                        VStack(spacing: 0) {
                            ForEach(types) { category in
                                row(category.title, icon: category.icon, count: model.summary(of: category)?.count ?? 0,
                                    scope: .category(category))
                            }
                            ForEach(smart) { album in
                                row(album.title, icon: "square.stack", count: album.count, scope: album.scope)
                            }
                        }
                        .background(Color.surface, in: RoundedRectangle(cornerRadius: 20, style: .continuous))
                    }
                    heading("My albums")
                    if own.isEmpty {
                        Text(model.isLimited
                            ? "Albums need access to all photos."
                            : "Albums you make in the Photos app show up here.")
                            .foregroundColor(.subdued)
                    }
                    LazyVGrid(columns: columns, spacing: 18) {
                        ForEach(own) { album in
                            NavigationLink(value: album.scope) { cover(album) }
                                .buttonStyle(CardButtonStyle())
                                .accessibilityIdentifier("album")
                        }
                    }
                }
                .padding(.horizontal, 16)
                .padding(.vertical, 12)
            }
            .background(Color.canvas.ignoresSafeArea())
            .navigationTitle("Albums")
            .toolbar { ToolbarItem(placement: .navigationBarTrailing) { ChuteButton(model: model) } }
            .navigationDestination(for: Scope.self) { ScopeView(model: model, scope: $0) }
        }
    }

    private func heading(_ text: String) -> some View {
        Text(text).font(.title2.bold()).padding(.top, 20)
    }

    private func row(_ title: String, icon: String, count: Int, scope: Scope) -> some View {
        NavigationLink(value: scope) {
            HStack(spacing: 14) {
                Image(systemName: icon).frame(width: 28)
                Text(title)
                Spacer()
                Text(count.formatted()).monospacedDigit().foregroundColor(.subdued)
                Image(systemName: "chevron.right").font(.footnote.bold()).foregroundColor(.subdued)
            }
            .foregroundColor(.white)
            .padding(.horizontal, 16)
            .frame(minHeight: 52)
            .contentShape(Rectangle())
        }
    }

    private func cover(_ album: Album) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            Color.clear.aspectRatio(1, contentMode: .fit)
                .overlay { ThumbnailView(asset: album.cover, pixels: 600) }
                .clipShape(RoundedRectangle(cornerRadius: 20, style: .continuous))
            Text(album.title).font(.headline).lineLimit(1)
            Text(album.count.formatted()).font(.subheadline.monospacedDigit()).foregroundColor(.subdued)
        }
        .foregroundColor(.white)
        .accessibilityElement(children: .combine)
    }
}
