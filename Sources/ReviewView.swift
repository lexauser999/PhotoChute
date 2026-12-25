import PhotosUI
import SwiftUI

/// The home screen: where to continue, and which months are finished.
struct ReviewView: View {
    @ObservedObject var model: GalleryModel

    var body: some View {
        let months = model.months
        let years = Dictionary(grouping: months, by: \.month.year)
        NavigationStack {
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 12) {
                    if model.isLimited { limited }
                    if let month = model.suggestedMonth {
                        continueCard(month)
                    } else {
                        EmptyNote(
                            icon: "checkmark.circle.fill", title: months.isEmpty ? "No photos yet" : "Everything is reviewed",
                            text: months.isEmpty ? "Photos and videos you take will show up here."
                                : "New photos will show up here.", color: .kept)
                    }
                    quickPicks.padding(.top, 12)
                    ForEach(years.keys.sorted(by: >), id: \.self) { year in
                        let inYear = years[year] ?? []
                        HStack(alignment: .firstTextBaseline) {
                            Text(year == 0 ? "No date" : String(year)).font(.title2.bold())
                            Spacer()
                            Text("\(inYear.filter { $0.left == 0 }.count) of \(inYear.count) done")
                                .font(.subheadline).foregroundColor(.subdued)
                        }
                        .padding(.top, 20)
                        ForEach(inYear) { monthRow($0) }
                    }
                }
                .padding(.horizontal, 16)
                .padding(.bottom, 24)
            }
            .background(Color.canvas.ignoresSafeArea())
            .navigationTitle("Review")
            .toolbar { ToolbarItem(placement: .navigationBarTrailing) { ChuteButton(model: model) } }
            .navigationDestination(for: Scope.self) { ScopeView(model: model, scope: $0) }
        }
    }

    private func continueCard(_ month: GalleryModel.MonthSummary) -> some View {
        let hasBegun = month.left < month.total
        return Button { model.review(.month(month.month)) } label: {
            ThumbnailView(asset: month.cover, pixels: 1200)
                .frame(height: 300)
                .overlay {
                    LinearGradient(colors: [.clear, .black.opacity(0.75)], startPoint: .center, endPoint: .bottom)
                }
                .overlay(alignment: .bottomLeading) {
                    HStack(alignment: .bottom) {
                        VStack(alignment: .leading, spacing: 6) {
                            Text(hasBegun ? "Continue" : "Start with").font(.subheadline.weight(.semibold)).opacity(0.85)
                            Text(month.month.title).font(.title.bold())
                            Text("\(month.left.formatted()) of \(month.total.formatted()) left")
                                .font(.subheadline.monospacedDigit())
                            ProgressLine(done: 1 - Double(month.left) / Double(max(1, month.total)))
                                .frame(maxWidth: 180)
                        }
                        Spacer()
                        Image(systemName: "play.fill")
                            .font(.title3).foregroundColor(.black)
                            .frame(width: 54, height: 54).background(.white, in: Circle())
                    }
                    .padding(20)
                }
                .clipShape(RoundedRectangle(cornerRadius: 28, style: .continuous))
        }
        .buttonStyle(CardButtonStyle())
        .accessibilityElement(children: .combine)
        .accessibilityIdentifier("continueReview")
    }

    private var quickPicks: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 12) {
                pick(.category(.onThisDay), icon: "calendar", summary: model.summary(of: .onThisDay))
                pick(.category(.screenshots), icon: "camera.viewfinder", summary: model.summary(of: .screenshots))
                pick(.longestVideos, icon: "video", summary: model.summary(of: .videos))
                pick(.random, icon: "shuffle", summary: nil)
                pick(.all, icon: "photo.stack", summary: nil)
            }
            .padding(.horizontal, 16)
        }
        .padding(.horizontal, -16)
    }

    /// Hidden when there is nothing in it. Random and All are always offered.
    @ViewBuilder private func pick(_ scope: Scope, icon: String, summary: PhotoLibrary.Summary?) -> some View {
        if summary != nil || scope == .random || scope == .all {
            Button { model.review(scope) } label: {
                VStack(alignment: .leading, spacing: 4) {
                    Image(systemName: icon).font(.title3)
                    Spacer()
                    Text(scope.title).font(.subheadline.weight(.semibold)).lineLimit(2)
                    Text(summary.map { itemCount($0.count) } ?? "\(model.totalLeft.formatted()) left")
                        .font(.caption.monospacedDigit()).opacity(0.8)
                }
                .multilineTextAlignment(.leading)
                .padding(14)
                .frame(width: 128, height: 140, alignment: .leading)
                .background {
                    if let cover = summary?.cover {
                        ThumbnailView(asset: cover).overlay(Color.black.opacity(0.45))
                    } else {
                        Color.surface
                    }
                }
                .clipShape(RoundedRectangle(cornerRadius: 20, style: .continuous))
            }
            .buttonStyle(CardButtonStyle())
            .accessibilityElement(children: .combine)
            .accessibilityIdentifier("pick-\(scope.title)")
        }
    }

    private func monthRow(_ item: GalleryModel.MonthSummary) -> some View {
        let isDone = item.left == 0
        return HStack(spacing: 14) {
            Button { model.review(.month(item.month)) } label: {
                HStack(spacing: 14) {
                    ThumbnailView(asset: item.cover, pixels: 200)
                        .frame(width: 60, height: 60)
                        .clipShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
                        .opacity(isDone ? 0.55 : 1)
                    VStack(alignment: .leading, spacing: 6) {
                        Text(item.month.name).font(.headline).foregroundColor(isDone ? .subdued : .white)
                        if isDone {
                            Label("Done", systemImage: "checkmark.circle.fill")
                                .font(.subheadline).foregroundColor(.kept)
                        } else {
                            Text("\(item.left.formatted()) of \(item.total.formatted()) left")
                                .font(.subheadline.monospacedDigit()).foregroundColor(.subdued)
                            ProgressLine(done: 1 - Double(item.left) / Double(max(1, item.total)), height: 3)
                        }
                    }
                    Spacer(minLength: 0)
                }
            }
            .buttonStyle(CardButtonStyle())
            .accessibilityElement(children: .combine)
            .accessibilityIdentifier("month")
            NavigationLink(value: Scope.month(item.month)) {
                Image(systemName: "square.grid.3x3").foregroundColor(.subdued).frame(width: 44, height: 44)
            }
            .accessibilityLabel("Browse \(item.month.title)")
            .accessibilityIdentifier("browseMonth")
        }
        .padding(10)
        .background(Color.surface, in: RoundedRectangle(cornerRadius: 22, style: .continuous))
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
