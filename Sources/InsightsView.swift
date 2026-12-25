import Charts
import SwiftUI

struct InsightsView: View {
    @ObservedObject var model: GalleryModel
    @State private var stats: LibraryStats?
    @State private var measured: Int?

    /// White at different strengths, so no colour competes with the chute's orange.
    private let shades: [LibraryStats.Group: Double] = [.videos: 0.95, .photos: 0.6, .livePhotos: 0.38, .screenshots: 0.2]

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 16) {
                    if let stats {
                        library(stats)
                        progress
                        if stats.years.count > 1 { years(stats) }
                        if !stats.largestVideos.isEmpty { largest(stats) }
                        cleaned
                    } else {
                        ProgressView().tint(.white).frame(maxWidth: .infinity, minHeight: 300)
                    }
                }
                .padding(.horizontal, 16)
                .padding(.vertical, 12)
            }
            .background(Color.canvas.ignoresSafeArea())
            .navigationTitle("Insights")
            .toolbar { ToolbarItem(placement: .navigationBarTrailing) { ChuteButton(model: model) } }
            .navigationDestination(for: Scope.self) { ScopeView(model: model, scope: $0) }
        }
        .task(id: model.version) { await measure() }
    }

    /// Counts appear at once. Sizes take longer and fill in as they are read.
    private func measure() async {
        let infos = model.items.map(\.info)
        // The longest videos hold the most, so they are measured first.
        let assets = model.items.sorted { $0.info.duration > $1.info.duration }.map(\.asset)
        if stats == nil { stats = await Self.stats(infos, [:]) }
        measured = 0
        let sizes = await SizeIndex.shared.sizes(of: assets) { done, sizes in
            Task {
                let partial = await Self.stats(infos, sizes)
                await MainActor.run {
                    guard measured != nil else { return }
                    stats = partial
                    measured = done
                }
            }
        }
        guard !Task.isCancelled else { return }
        stats = await Self.stats(infos, sizes)
        measured = nil
    }

    nonisolated private static func stats(_ infos: [MediaInfo], _ sizes: [String: Int64]) async -> LibraryStats {
        LibraryStats(infos, sizes: sizes)
    }

    // MARK: Cards

    private func library(_ stats: LibraryStats) -> some View {
        let groups = LibraryStats.Group.allCases.filter { stats.counts[$0] != nil }
        let hasSizes = stats.totalBytes > 0
        func share(_ group: LibraryStats.Group) -> Double {
            hasSizes
                ? Double(stats.bytes[group] ?? 0) / Double(stats.totalBytes)
                : Double(stats.counts[group] ?? 0) / Double(max(1, model.items.count))
        }
        return card(itemCount(model.items.count), note: hasSizes ? "About \(sizeText(stats.totalBytes))" : nil) {
            GeometryReader { space in
                HStack(spacing: 2) {
                    ForEach(groups) { group in
                        Rectangle().fill(.white.opacity(shades[group] ?? 0.2))
                            .frame(width: max(2, (space.size.width - 6) * share(group)))
                    }
                }
            }
            .frame(height: 18)
            .clipShape(Capsule())
            .accessibilityHidden(true)
            VStack(spacing: 0) {
                ForEach(groups) { group in
                    NavigationLink(value: Scope.category(group.category)) {
                        HStack(spacing: 12) {
                            Circle().fill(.white.opacity(shades[group] ?? 0.2)).frame(width: 12, height: 12)
                            Text(group.rawValue)
                            Spacer()
                            VStack(alignment: .trailing, spacing: 1) {
                                Text((stats.counts[group] ?? 0).formatted())
                                if let bytes = stats.bytes[group] {
                                    Text(sizeText(bytes)).font(.footnote).foregroundColor(.subdued)
                                }
                            }
                            .monospacedDigit()
                            Image(systemName: "chevron.right").font(.footnote.bold()).foregroundColor(.subdued)
                        }
                        .foregroundColor(.white)
                        .frame(minHeight: 48)
                        .contentShape(Rectangle())
                    }
                }
            }
            if let measured, model.items.count > 2000 {
                Text("Measuring sizes: \(measured.formatted()) of \(model.items.count.formatted())")
                    .font(.footnote.monospacedDigit()).foregroundColor(.subdued)
            }
        }
    }

    private var progress: some View {
        let total = model.items.count
        let done = total - model.totalLeft
        let months = model.months
        let share = total == 0 ? 0 : Double(done) / Double(total)
        return card("\(share.formatted(.percent.precision(.fractionLength(0)))) reviewed",
                    note: "\(done.formatted()) of \(itemCount(total))") {
            ProgressLine(done: share, height: 10)
            Text("\(months.filter { $0.left == 0 }.count.formatted()) of \(months.count.formatted()) months finished")
                .font(.subheadline.monospacedDigit()).foregroundColor(.subdued)
        }
    }

    private func years(_ stats: LibraryStats) -> some View {
        let top = stats.years.max { $0.count < $1.count }
        return card(top.map { "\(String($0.year)) was your busiest year" } ?? "", note: "Photos and videos per year") {
            Chart(stats.years, id: \.year) { item in
                BarMark(x: .value("Year", String(item.year)), y: .value("Items", item.count))
                    .foregroundStyle(.white.opacity(item.year == top?.year ? 0.95 : 0.4))
                    .cornerRadius(4)
            }
            .chartXAxis {
                // Too many labels would overlap.
                let step = max(1, Int((Double(stats.years.count) / 6).rounded(.up)))
                AxisMarks(values: stride(from: step / 2, to: stats.years.count, by: step).map { String(stats.years[$0].year) }) { value in
                    // At its natural width, since the last label would otherwise be cut off.
                    AxisValueLabel { Text(value.as(String.self) ?? "").fixedSize() }.foregroundStyle(Color.subdued)
                }
            }
            .chartYAxis {
                AxisMarks(values: .automatic(desiredCount: 3)) {
                    AxisGridLine().foregroundStyle(.white.opacity(0.1))
                    AxisValueLabel().foregroundStyle(Color.subdued)
                }
            }
            .frame(height: 180)
        }
    }

    private func largest(_ stats: LibraryStats) -> some View {
        let ids = stats.largestVideos.map(\.id)
        return card("Largest videos", note: nil) {
            VStack(spacing: 8) {
                ForEach(stats.largestVideos, id: \.id) { video in
                    if let item = model.item(video.id) {
                        Button { Viewer.open(ids, at: video.id, model: model) } label: {
                            HStack(spacing: 14) {
                                ThumbnailView(asset: item.asset, pixels: 200)
                                    .frame(width: 56, height: 56)
                                    .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
                                VStack(alignment: .leading, spacing: 2) {
                                    Text(item.day).lineLimit(1)
                                    Text(durationText(item.info.duration)).font(.subheadline).foregroundColor(.subdued)
                                }
                                Spacer()
                                Text(sizeText(video.bytes)).font(.headline)
                            }
                            .monospacedDigit()
                            .foregroundColor(.white)
                        }
                        .buttonStyle(CardButtonStyle())
                    }
                }
            }
        }
    }

    private var cleaned: some View {
        card(model.deletedCount == 0 ? "Nothing deleted yet" : "\(itemCount(model.deletedCount)) deleted",
             note: model.deletedBytes > 0 ? "About \(sizeText(model.deletedBytes))" : nil) {
            Text("Deleted items stay in Recently Deleted for about 30 days. The space is free after that, or sooner if you empty it in the Photos app.")
                .font(.footnote).foregroundColor(.subdued)
        }
    }

    private func card<Content: View>(
        _ title: String, note: String?, @ViewBuilder content: () -> Content
    ) -> some View {
        VStack(alignment: .leading, spacing: 14) {
            VStack(alignment: .leading, spacing: 2) {
                Text(title).font(.title2.bold().monospacedDigit())
                if let note { Text(note).font(.subheadline.monospacedDigit()).foregroundColor(.subdued) }
            }
            content()
        }
        .padding(18)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Color.surface, in: RoundedRectangle(cornerRadius: 24, style: .continuous))
    }
}
