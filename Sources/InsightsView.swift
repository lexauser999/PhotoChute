import Charts
import SwiftUI

struct InsightsView: View {
    @ObservedObject var model: GalleryModel
    @State private var measure = Measure.items

    private enum Measure: String, CaseIterable { case items = "Items", space = "Space" }

    /// White at different strengths, so no colour competes with the chute's orange.
    private let shades: [LibraryStats.Group: Double] = [.videos: 0.95, .photos: 0.6, .livePhotos: 0.38, .screenshots: 0.2]

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 16) {
                    if let stats = model.stats {
                        library(stats)
                        places(stats)
                        if !stats.largest.isEmpty { largest(stats) }
                        if stats.largestMonths.count > 1 { heaviestMonths(stats) }
                        if stats.years.count > 1 { years(stats) }
                        habits(stats)
                        records(stats)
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
        .task(id: model.version) { await model.measure() }
    }

    // MARK: Cards

    private func library(_ stats: LibraryStats) -> some View {
        let groups = LibraryStats.Group.allCases.filter { stats.groups[$0] != nil }
        let hasSizes = stats.totalBytes > 0
        func share(_ group: LibraryStats.Group) -> Double {
            hasSizes
                ? Double(stats.groups[group]?.bytes ?? 0) / Double(stats.totalBytes)
                : Double(stats.groups[group]?.count ?? 0) / Double(max(1, model.items.count))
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
                    row(group.rawValue, total: stats.groups[group], scope: .category(group.category)) {
                        Circle().fill(.white.opacity(shades[group] ?? 0.2)).frame(width: 12, height: 12)
                    }
                }
            }
            if let measured = model.measured, model.items.count > 2000 {
                Text("Measuring sizes: \(measured.formatted()) of \(model.items.count.formatted())")
                    .font(.footnote.monospacedDigit()).foregroundColor(.subdued)
            }
        }
    }

    /// Kinds of items that are usually worth a look. Each one opens as a grid that can be reviewed.
    @ViewBuilder private func places(_ stats: LibraryStats) -> some View {
        if stats.series.count + stats.oldScreenshots.count > 0 {
            card("Good places to start", note: nil) {
                VStack(spacing: 0) {
                    if stats.series.count > 0 {
                        row("Taken seconds apart", total: stats.series, scope: .quickSeries) {
                            Image(systemName: "square.stack.3d.up").frame(width: 28)
                        }
                    }
                    if stats.oldScreenshots.count > 0 {
                        row("Screenshots over a year old", total: stats.oldScreenshots, scope: .oldScreenshots) {
                            Image(systemName: "camera.viewfinder").frame(width: 28)
                        }
                    }
                }
            }
        }
    }

    private func largest(_ stats: LibraryStats) -> some View {
        card("Largest files", note: nil) {
            VStack(spacing: 8) {
                ForEach(stats.largest, id: \.self) { id in
                    if let item = model.item(id) {
                        Button { Viewer.open(stats.largest, at: id, model: model) } label: { fileRow(item) }
                            .buttonStyle(CardButtonStyle())
                    }
                }
            }
            // The full order is only known once every size has been read.
            if model.measured == nil {
                NavigationLink(value: Scope.largest) {
                    Text("See all by size").font(.headline).foregroundColor(.white)
                        .frame(maxWidth: .infinity, minHeight: 46)
                        .background(.white.opacity(0.1), in: RoundedRectangle(cornerRadius: 16, style: .continuous))
                }
                .accessibilityIdentifier("allBySize")
            }
        }
    }

    private func fileRow(_ item: Item) -> some View {
        HStack(spacing: 14) {
            ThumbnailView(asset: item.asset, pixels: 200)
                .frame(width: 56, height: 56)
                .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
            VStack(alignment: .leading, spacing: 2) {
                Text(item.day).lineLimit(1)
                Text(item.info.kind == .video ? "Video, \(durationText(item.info.duration))" : "Photo")
                    .font(.subheadline).foregroundColor(.subdued)
            }
            Spacer()
            FileSizeText(item: item).font(.headline)
        }
        .monospacedDigit()
        .foregroundColor(.white)
    }

    private func heaviestMonths(_ stats: LibraryStats) -> some View {
        let top = Array(stats.largestMonths.prefix(5))
        let most = Double(max(1, top.first?.total.bytes ?? 1))
        return card("\(top[0].month.title) takes the most space", note: "Largest months") {
            VStack(spacing: 0) {
                ForEach(top, id: \.month) { entry in
                    NavigationLink(value: Scope.month(entry.month)) {
                        VStack(alignment: .leading, spacing: 6) {
                            HStack {
                                Text(entry.month.title)
                                Spacer()
                                Text(sizeText(entry.total.bytes)).monospacedDigit()
                                Image(systemName: "chevron.right").font(.footnote.bold()).foregroundColor(.subdued)
                            }
                            ProgressLine(done: Double(entry.total.bytes) / most, height: 5)
                        }
                        .foregroundColor(.white)
                        .frame(minHeight: 54)
                        .contentShape(Rectangle())
                    }
                }
            }
        }
    }

    private func years(_ stats: LibraryStats) -> some View {
        func value(_ year: LibraryStats.Year) -> Double {
            measure == .items ? Double(year.total.count) : Double(year.total.bytes)
        }
        let top = stats.years.max { value($0) < value($1) }?.year
        let title = top.map { measure == .items ? "\(String($0)) was your busiest year" : "\(String($0)) takes the most space" }
        return card(title ?? "", note: measure == .items ? "Photos and videos per year" : "File size per year") {
            Picker("Show", selection: $measure) {
                ForEach(Measure.allCases, id: \.self) { Text($0.rawValue) }
            }
            .pickerStyle(.segmented)
            Chart(stats.years, id: \.year) { year in
                BarMark(x: .value("Year", String(year.year)), y: .value(measure.rawValue, value(year)))
                    .foregroundStyle(.white.opacity(year.year == top ? 0.95 : 0.4))
                    .cornerRadius(4)
            }
            .chartXAxis { labels(stats.years.map { String($0.year) }) }
            .chartYAxis {
                AxisMarks(values: .automatic(desiredCount: 3)) { mark in
                    AxisGridLine().foregroundStyle(.white.opacity(0.1))
                    AxisValueLabel {
                        let number = mark.as(Double.self) ?? 0
                        Text(measure == .items ? Int(number).formatted() : sizeText(Int64(number)))
                    }
                    .foregroundStyle(Color.subdued)
                }
            }
            .frame(height: 180)
        }
    }

    /// Few enough that they don't overlap.
    private func labels(_ all: [String]) -> some AxisContent {
        let step = max(1, Int((Double(all.count) / 6).rounded(.up)))
        return AxisMarks(values: stride(from: step / 2, to: all.count, by: step).map { all[$0] }) { value in
            // At its natural width, since the last label would otherwise be cut off.
            AxisValueLabel { Text(value.as(String.self) ?? "").fixedSize() }.foregroundStyle(Color.subdued)
        }
    }

    @ViewBuilder private func habits(_ stats: LibraryStats) -> some View {
        if let hour = Self.top(stats.hours), let weekday = Self.top(stats.weekdays) {
            let calendar = Calendar.current
            let days = (0..<7).map { ($0 + calendar.firstWeekday - 1) % 7 }
            card("You take the most around \(Self.hourName(hour))", note: "By hour of the day") {
                bars((0..<24).map { (Self.hourName($0), stats.hours[$0], $0 == hour) })
                Text("\(calendar.standaloneWeekdaySymbols[weekday]) is your busiest day of the week")
                    .font(.headline).padding(.top, 6)
                bars(days.map { (calendar.shortStandaloneWeekdaySymbols[$0], stats.weekdays[$0], $0 == weekday) })
            }
        }
    }

    private func bars(_ values: [(name: String, count: Int, isTop: Bool)]) -> some View {
        Chart(values, id: \.name) { value in
            BarMark(x: .value("When", value.name), y: .value("Items", value.count))
                .foregroundStyle(.white.opacity(value.isTop ? 0.95 : 0.4))
                .cornerRadius(3)
        }
        .chartXAxis { labels(values.map(\.name)) }
        .chartYAxis(.hidden)
        .frame(height: 110)
    }

    private static func top(_ counts: [Int]) -> Int? {
        counts.indices.max { counts[$0] < counts[$1] }.flatMap { counts[$0] > 0 ? $0 : nil }
    }

    private static func hourName(_ hour: Int) -> String {
        let date = Calendar.current.date(bySettingHour: hour, minute: 0, second: 0, of: Date()) ?? Date()
        return date.formatted(.dateTime.hour())
    }

    private func records(_ stats: LibraryStats) -> some View {
        card("Your library in numbers", note: nil) {
            VStack(spacing: 0) {
                if let first = stats.oldest, let item = model.item(first.id) {
                    Button { Viewer.open([item.id], at: item.id, model: model) } label: { fact("First photo or video", item.day, opens: true) }
                }
                if let busiest = stats.busiestDay {
                    NavigationLink(value: Scope.month(busiest.month)) {
                        fact("Busiest day", "\(busiest.month.dayText(busiest.day)), \(itemCount(busiest.count))", opens: true)
                    }
                }
                if let longest = stats.longestVideo, let item = model.item(longest.id) {
                    Button { Viewer.open([item.id], at: item.id, model: model) } label: {
                        fact("Longest video", durationText(longest.duration), opens: true)
                    }
                    fact("All videos together", durationText(stats.videoSeconds))
                }
                fact("Average per active month", itemCount(stats.perActiveMonth))
                fact("Favourites", stats.favourites.formatted())
            }
        }
    }

    private func fact(_ name: String, _ value: String, opens: Bool = false) -> some View {
        HStack(spacing: 10) {
            Text(name).foregroundColor(.subdued)
            Spacer()
            Text(value).monospacedDigit().multilineTextAlignment(.trailing)
            if opens { Image(systemName: "chevron.right").font(.footnote.bold()).foregroundColor(.subdued) }
        }
        .font(.subheadline)
        .foregroundColor(.white)
        .frame(minHeight: 46)
        .contentShape(Rectangle())
        .accessibilityElement(children: .combine)
    }

    private func row<Icon: View>(
        _ title: String, total: LibraryStats.Total?, scope: Scope, @ViewBuilder icon: () -> Icon
    ) -> some View {
        NavigationLink(value: scope) {
            HStack(spacing: 12) {
                icon()
                Text(title).multilineTextAlignment(.leading)
                Spacer()
                VStack(alignment: .trailing, spacing: 1) {
                    Text((total?.count ?? 0).formatted())
                    if let bytes = total?.bytes, bytes > 0 {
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
        .accessibilityIdentifier("insight-\(title)")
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
