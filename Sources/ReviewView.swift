import PhotosUI
import SwiftUI

/// The home screen: pick a month or a mix, and start swiping.
struct ReviewView: View {
    let model: GalleryModel
    @ObservedObject var feed: LibraryFeed
    @State private var path: [Scope] = []

    private let columns = Array(repeating: GridItem(.flexible(), spacing: 10), count: 4)

    var body: some View {
        let months = model.months
        let years = Dictionary(grouping: months, by: \.month.year)
        NavigationStack(path: $path) {
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 14) {
                    if model.isLimited { limited }
                    quickPicks
                    if let latest = months.first {
                        covers(latest)
                    } else {
                        EmptyNote(
                            icon: "photo.on.rectangle", title: "No photos yet",
                            text: "Photos and videos you take will show up here.")
                    }
                    ForEach(years.keys.sorted(by: >), id: \.self) { year in
                        Text(year == 0 ? "No date" : String(year)).font(.title2.bold()).padding(.top, 16)
                        LazyVGrid(columns: columns, spacing: 10) {
                            // January first, as on a calendar.
                            ForEach((years[year] ?? []).reversed()) { monthTile($0) }
                        }
                    }
                }
                .padding(.horizontal, 16)
                .padding(.top, 6)
                .padding(.bottom, 24)
            }
            .page("Review", model: model)
            .navigationDestination(for: Scope.self) { ScopeView(model: model, scope: $0) }
        }
    }

    // MARK: Large covers

    /// The newest photos first, and then the month they belong to.
    private func covers(_ latest: GalleryModel.MonthSummary) -> some View {
        let recent = model.targetCount(.recent)
        return ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 12) {
                if recent > 0 {
                    let date = latest.newestDate
                    cover(
                        "Recents",
                        text: "\(date.map { Recent.isThisWeek($0, now: Date()) } ?? false ? "This week" : "Last photos")  ·  \(itemCount(recent))",
                        asset: latest.newest, id: "recents") { model.review(.recent) }
                }
                // The tiles below start on the first day of a month. This one starts with the last.
                cover(
                    latest.month.title, text: "\(itemCount(latest.total)), newest first",
                    asset: latest.cover, id: "latestMonth") { model.review(.month(latest.month), isReversed: true) }
            }
            .snapTargets()
            .padding(.horizontal, 16)
        }
        .snapping()
        .padding(.horizontal, -16)
    }

    private func cover(
        _ title: String, text: String, asset: PHAsset?, id: String, action: @escaping () -> Void
    ) -> some View {
        Button(action: action) {
            ThumbnailView(asset: asset, pixels: 1200)
                // A little narrower than the screen, so the next one shows.
                .frame(width: UIScreen.main.bounds.width - 46, height: 218)
                .overlay {
                    LinearGradient(colors: [.clear, .black.opacity(0.75)], startPoint: .center, endPoint: .bottom)
                }
                .overlay(alignment: .bottomLeading) {
                    VStack(alignment: .leading, spacing: 3) {
                        Text(title).font(.title2.bold())
                        Text(text).font(.subheadline.monospacedDigit()).opacity(0.8)
                    }
                    .padding(18)
                }
                .clipShape(RoundedRectangle(cornerRadius: 26, style: .continuous))
        }
        .buttonStyle(CardButtonStyle())
        .accessibilityElement(children: .combine)
        .accessibilityIdentifier(id)
    }

    // MARK: Coloured tiles

    private var quickPicks: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 10) {
                pick(.random, icon: "shuffle", color: .peach, count: nil)
                pick(.category(.onThisDay), icon: "calendar", color: .butter, count: model.summary(of: .onThisDay)?.count)
                pick(.category(.screenshots), icon: "camera.viewfinder", color: .mint, count: model.summary(of: .screenshots)?.count)
                pick(.longestVideos, icon: "video", color: .sky, count: model.summary(of: .videos)?.count)
                pick(.quickSeries, icon: "square.stack.3d.up", color: .lilac, count: model.targetCount(.quickSeries))
                pick(.shortVideos, icon: "timer", color: .rose, count: model.targetCount(.shortVideos))
                pick(.all, icon: "photo.stack", color: .sand, count: model.items.count)
            }
            .padding(.horizontal, 16)
        }
        .padding(.horizontal, -16)
    }

    /// Hidden when there is nothing in it. Random and All are always offered.
    @ViewBuilder private func pick(_ scope: Scope, icon: String, color: Color, count: Int?) -> some View {
        if count ?? 0 > 0 || scope == .random || scope == .all {
            Button { model.review(scope) } label: {
                VStack(alignment: .leading, spacing: 12) {
                    Image(systemName: icon).font(.headline).frame(height: 22)
                    Text(scope.title).font(.subheadline.weight(.semibold)).lineLimit(1)
                }
                .foregroundColor(.ink)
                .padding(.horizontal, 13)
                .padding(.vertical, 12)
                .frame(minWidth: 106, minHeight: 72, alignment: .leading)
                .overlay(alignment: .topTrailing) {
                    if let count {
                        Text(count.formatted()).font(.subheadline.weight(.medium).monospacedDigit())
                            .foregroundColor(.ink.opacity(0.7)).frame(height: 22).padding(.horizontal, 13).padding(.vertical, 12)
                    }
                }
                .background {
                    color.overlay(LinearGradient(colors: [.clear, .black.opacity(0.12)], startPoint: .top, endPoint: .bottom))
                }
                .clipShape(RoundedRectangle(cornerRadius: 18, style: .continuous))
                .fixedSize()
            }
            .buttonStyle(CardButtonStyle())
            .accessibilityElement(children: .combine)
            .accessibilityIdentifier("pick-\(scope.title)")
        }
    }

    // MARK: Months

    private func monthTile(_ item: GalleryModel.MonthSummary) -> some View {
        let isFinished = item.reached >= item.total && item.reached > 0
        return Button { model.review(.month(item.month)) } label: {
            ThumbnailView(asset: item.cover, pixels: 360)
                .aspectRatio(0.75, contentMode: .fit)
                .overlay {
                    LinearGradient(colors: [.clear, .black.opacity(0.75)], startPoint: .center, endPoint: .bottom)
                }
                .overlay(alignment: .top) {
                    if item.reached > 0, !isFinished {
                        ProgressLine(done: Double(item.reached) / Double(max(1, item.total)), height: 5)
                            .padding(2).background(.black.opacity(0.45), in: Capsule()).padding(9)
                    }
                }
                .overlay(alignment: .topTrailing) {
                    if isFinished {
                        Image(systemName: "checkmark.circle.fill")
                            .symbolRenderingMode(.palette).foregroundStyle(Color.ink, Color.kept)
                            .font(.headline).padding(8)
                    }
                }
                .overlay(alignment: .bottomLeading) {
                    VStack(alignment: .leading, spacing: 0) {
                        Text(item.month.shortName).font(.headline)
                        Text(item.total.formatted()).font(.subheadline.monospacedDigit()).opacity(0.8)
                    }
                    .lineLimit(1).minimumScaleFactor(0.7)
                    .padding(10)
                }
                .clipShape(RoundedRectangle(cornerRadius: 18, style: .continuous))
        }
        .buttonStyle(CardButtonStyle())
        .contextMenu {
            Button { path.append(.month(item.month)) } label: { Label("Browse as Grid", systemImage: "square.grid.3x3") }
            Button { model.review(.month(item.month), isReversed: true) } label: {
                Label("Newest First", systemImage: "arrow.up.arrow.down")
            }
        }
        .accessibilityElement(children: .ignore)
        .accessibilityAddTraits(.isButton)
        .accessibilityLabel([
            item.month.title, itemCount(item.total),
            isFinished ? "Finished" : item.reached > 0 ? "\(item.reached.formatted()) reviewed" : nil,
        ].compactMap { $0 }.joined(separator: ", "))
        .accessibilityIdentifier("month")
    }

    private var limited: some View {
        Button {
            guard let front = Presenter.front else { return }
            PHPhotoLibrary.shared().presentLimitedLibraryPicker(from: front)
        } label: {
            Label("PhotoChute only sees the photos you selected. Select more", systemImage: "lock")
                .font(.footnote).multilineTextAlignment(.leading)
                .padding(14).frame(maxWidth: .infinity, alignment: .leading)
        }
        .buttonStyle(TileButtonStyle())
    }
}

private extension View {
    /// Covers stop at their edge from iOS 17 on. Before that they scroll freely.
    @ViewBuilder func snapTargets() -> some View {
        if #available(iOS 17, *) { scrollTargetLayout() } else { self }
    }

    @ViewBuilder func snapping() -> some View {
        if #available(iOS 17, *) { scrollTargetBehavior(.viewAligned) } else { self }
    }
}
