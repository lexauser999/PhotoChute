import PhotosUI
import SwiftUI

/// The home screen: pick a month or a mix, and start swiping.
struct ReviewView: View {
    let model: GalleryModel
    @ObservedObject var feed: LibraryFeed
    @State private var path: [Scope] = []

    @Environment(\.dynamicTypeSize) private var textSize

    /// Very large text needs wider tiles.
    private var columns: [GridItem] {
        Array(repeating: GridItem(.flexible(), spacing: 10), count: textSize.isAccessibilitySize ? 2 : 4)
    }

    var body: some View {
        let months = model.months
        let years = Dictionary(grouping: months, by: \.month.year)
        NavigationStack(path: $path) {
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 14) {
                    SignatureNotice()
                    if model.isLimited { limited }
                    quickPicks
                    if let latest = months.first {
                        covers(latest, started: model.startedMonth(in: months))
                    } else {
                        EmptyNote(
                            icon: "photo.on.rectangle", title: "No photos yet",
                            text: "Photos and videos you take will show up here.")
                    }
                    ForEach(years.keys.sorted(by: >), id: \.self) { year in
                        Text(year == 0 ? "No date" : String(year)).font(.title2.bold()).padding(.top, 16)
                            .accessibilityAddTraits(.isHeader)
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

    /// The newest photos first, and then the month that was left halfway.
    private func covers(_ latest: GalleryModel.MonthSummary, started: GalleryModel.MonthSummary?) -> some View {
        let recent = model.targetCount(.recent)
        let isNew = latest.newestDate.map { Recent.isThisWeek($0, now: Date()) } ?? false
        // A little narrower than the screen if there is a second one, so that it shows.
        let width = UIScreen.main.bounds.width - (started == nil || recent == 0 ? 32 : 46)
        return ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 12) {
                if recent > 0 {
                    cover(
                        "Recents", text: "\(isNew ? "This week" : "Newest photos")  ·  \(itemCount(recent))",
                        asset: latest.newest, width: width, id: "recents") { model.review(.recent) }
                }
                if let started {
                    cover(
                        "Continue \(started.month.title)",
                        text: "\(started.done.formatted()) of \(started.total.formatted()) reviewed",
                        asset: started.cover, width: width, id: "continue") { model.resume(started.month) }
                }
            }
            .scrollTargetLayout()
            .padding(.horizontal, 16)
        }
        .scrollTargetBehavior(.viewAligned)
        .padding(.horizontal, -16)
    }

    private func cover(
        _ title: String, text: String, asset: PHAsset?, width: CGFloat, id: String, action: @escaping () -> Void
    ) -> some View {
        Button(action: action) {
            ThumbnailView(asset: asset, pixels: 1200)
                .frame(width: width, height: 218)
                .shadedForText()
                .overlay(alignment: .bottomLeading) {
                    VStack(alignment: .leading, spacing: 3) {
                        Text(title).font(.title2.bold())
                        Text(text).font(.subheadline.monospacedDigit())
                    }
                    .lineLimit(1).minimumScaleFactor(0.7)
                    .dynamicTypeSize(...DynamicTypeSize.accessibility1)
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
                pick(.category(.onThisDay), icon: "calendar", color: .butter, count: model.summary(of: .onThisDay)?.count)
                pick(.category(.screenshots), icon: "camera.viewfinder", color: .mint, count: model.summary(of: .screenshots)?.count)
                pick(.category(.videos), icon: "video", color: .sky, count: model.summary(of: .videos)?.count)
                pick(.similar, icon: "square.stack.3d.up", color: .lilac, count: nil)
                pick(.random, icon: "shuffle", color: .aqua, count: nil)
                pick(.all, icon: "photo.stack", color: .sand, count: model.items.count)
            }
            .padding(.horizontal, 16)
        }
        .padding(.horizontal, -16)
    }

    /// So that two and a half are in view, and it shows that there are more.
    private let pickWidth = (UIScreen.main.bounds.width - 36) / 2.6

    /// Hidden when there is nothing in it. Those without a count are always offered.
    @ViewBuilder private func pick(_ scope: Scope, icon: String, color: Color, count: Int?) -> some View {
        if count != 0 {
            Button {
                // These have a page of their own. The others start right away.
                if scope == .similar || scope == .category(.videos) { path.append(scope) } else { model.review(scope) }
            } label: {
                VStack(alignment: .leading, spacing: 12) {
                    Image(systemName: icon).font(.headline).frame(height: 22)
                    Text(scope.title).font(.subheadline.weight(.semibold)).lineLimit(1).minimumScaleFactor(0.8)
                }
                .foregroundColor(.ink)
                .padding(.horizontal, 13)
                .padding(.vertical, 12)
                .frame(width: pickWidth, alignment: .leading)
                .frame(minHeight: 72)
                .overlay(alignment: .topTrailing) {
                    if let count {
                        Text(count.formatted()).font(.subheadline.weight(.medium).monospacedDigit())
                            .foregroundColor(.ink.opacity(0.7)).frame(height: 22).padding(.horizontal, 13).padding(.vertical, 12)
                    }
                }
                .background(color, in: RoundedRectangle(cornerRadius: 18, style: .continuous))
                .dynamicTypeSize(...DynamicTypeSize.xLarge)
            }
            .buttonStyle(CardButtonStyle())
            .accessibilityElement(children: .combine)
            .accessibilityIdentifier("pick-\(scope.title)")
        }
    }

    // MARK: Months

    private func monthTile(_ item: GalleryModel.MonthSummary) -> some View {
        Button { model.review(.month(item.month)) } label: {
            ThumbnailView(asset: item.cover, pixels: textSize.isAccessibilitySize ? 700 : 360)
                .aspectRatio(0.75, contentMode: .fit)
                .shadedForText()
                .overlay(alignment: .top) {
                    if item.isStarted {
                        ProgressLine(done: Double(item.done) / Double(max(1, item.total)), height: 5)
                            .padding(2).background(.black.opacity(0.45), in: Capsule()).padding(9)
                    }
                }
                .overlay(alignment: .topTrailing) {
                    if item.isFinished {
                        Image(systemName: "checkmark.circle.fill")
                            .symbolRenderingMode(.palette).foregroundStyle(Color.ink, Color.kept)
                            .font(.headline).padding(8)
                    }
                }
                .overlay(alignment: .bottomLeading) {
                    VStack(alignment: .leading, spacing: 0) {
                        Text(item.month.shortName).font(.headline)
                        Text(item.total.formatted()).font(.subheadline.monospacedDigit())
                    }
                    .lineLimit(1).minimumScaleFactor(0.7)
                    .padding(10)
                    .dynamicTypeSize(...(textSize.isAccessibilitySize ? DynamicTypeSize.accessibility2 : .xLarge))
                }
                .clipShape(RoundedRectangle(cornerRadius: 18, style: .continuous))
        }
        .buttonStyle(CardButtonStyle())
        .contextMenu {
            if item.isStarted {
                Button { model.resume(item.month) } label: { Label("Continue", systemImage: "arrow.right") }
            }
            Button { path.append(.month(item.month)) } label: { Label("Browse as Grid", systemImage: "square.grid.3x3") }
            Button { model.review(.month(item.month), isReversed: true) } label: {
                Label("Newest First", systemImage: "arrow.up.arrow.down")
            }
        }
        .accessibilityLabel([
            item.month.title, itemCount(item.total),
            item.isFinished ? "Finished" : item.isStarted ? "\(item.done.formatted()) reviewed" : nil,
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
