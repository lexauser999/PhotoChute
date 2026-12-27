import Charts
import SwiftUI

struct InsightsView: View {
    let model: GalleryModel
    @ObservedObject var feed: LibraryFeed
    @State private var measure = Measure.items

    @State private var path: [Scope] = []
    @State private var free: Int64?
    @ObservedObject private var watch = SignatureWatch.shared

    private enum Measure: String, CaseIterable { case items = "Items", space = "Space" }

    /// The same colours as on the home screen.
    private let colors: [LibraryStats.Group: Color] = [.videos: .sky, .photos: .sand, .livePhotos: .lilac, .screenshots: .mint]
    /// Anything ranked by size keeps changing until all sizes are known.
    private var isMeasured: Bool { model.measured == nil }

    var body: some View {
        NavigationStack(path: $path) {
            ScrollView {
                VStack(alignment: .leading, spacing: 16) {
                    if let stats = model.stats {
                        saved
                        library(stats)
                        places(stats)
                        if isMeasured {
                            if !stats.largest.isEmpty { largest(stats) }
                            if stats.largestMonths.count > 1 { heaviestMonths(stats) }
                        } else {
                            placeholder("Largest files", rows: 5)
                            placeholder("Largest months", rows: 5)
                        }
                        if stats.years.count > 1 { years(stats) }
                        records(stats)
                        cleaned
                        card("Backup", note: nil) { BackupCard(model: model) }
                        lasting
                        about
                    } else {
                        ProgressView().tint(.white).frame(maxWidth: .infinity, minHeight: 300)
                    }
                }
                .padding(.horizontal, 16)
                .padding(.vertical, 12)
            }
            .page("Insights", model: model)
            .navigationDestination(for: Scope.self) { ScopeView(model: model, scope: $0) }
        }
        .task(id: model.version) {
            free = await VideoLibrary.freeSpace()
            await model.measure()
        }
    }

    // MARK: Cards

    private func library(_ stats: LibraryStats) -> some View {
        let groups = LibraryStats.Group.allCases.filter { stats.groups[$0] != nil }
        let hasSizes = stats.totalBytes > 0
        return card(itemCount(model.items.count), note: hasSizes ? "About \(sizeText(stats.totalBytes))" : nil) {
            VStack(alignment: .leading, spacing: 6) {
                split("Items", groups.map { ($0, Double(stats.groups[$0]?.count ?? 0)) })
                if hasSizes { split("Space", groups.map { ($0, Double(stats.groups[$0]?.bytes ?? 0)) }) }
            }
            VStack(spacing: 0) {
                ForEach(groups) { group in
                    row(group.rawValue, total: stats.groups[group], scope: .category(group.category)) {
                        Circle().fill(colors[group] ?? .sand).frame(width: 12, height: 12)
                    }
                }
            }
            if let measured = model.measured, model.items.count > 500 {
                VStack(alignment: .leading, spacing: 8) {
                    Text("Measuring sizes: \(measured.formatted()) of \(model.items.count.formatted()). The largest files and months follow after that.")
                        .font(.footnote.monospacedDigit()).foregroundColor(.subdued)
                    ProgressLine(done: Double(measured) / Double(max(1, model.items.count)))
                }
            }
        }
    }

    /// One bar, divided by kind.
    private func split(_ name: String, _ parts: [(group: LibraryStats.Group, value: Double)]) -> some View {
        let total = max(1, parts.reduce(0) { $0 + $1.value })
        return HStack(spacing: 10) {
            Text(name).font(.footnote).foregroundColor(.subdued)
                .lineLimit(1).fixedSize().frame(minWidth: 44, alignment: .leading)
                .dynamicTypeSize(...DynamicTypeSize.accessibility1)
            GeometryReader { space in
                HStack(spacing: 2) {
                    ForEach(parts, id: \.group) { part in
                        Rectangle().fill(colors[part.group] ?? .sand)
                            .frame(width: max(2, (space.size.width - 6) * part.value / total))
                    }
                }
            }
            .frame(height: 16)
            .clipShape(Capsule())
        }
        .accessibilityElement()
        .accessibilityLabel(name + ": " + parts.map {
            "\($0.group.rawValue) \(($0.value / total).formatted(.percent.precision(.fractionLength(0))))"
        }.joined(separator: ", "))
    }

    /// Kinds of items that are usually worth a look. Each one opens as a grid that can be reviewed.
    @ViewBuilder private func places(_ stats: LibraryStats) -> some View {
        let all: [(scope: Scope, title: String, icon: String)] = [
            (.oldScreenshots, "Screenshots over a year old", "camera.viewfinder"),
            (.shortVideos, "Videos under 3 seconds", "timer"),
            (.category(.screenRecordings), "Screen recordings", "record.circle"),
            (.largeVideos, "Videos over 100 MB", "video"),
        ]
        // Large videos can only be listed once every size has been read.
        let found = all.filter { stats.targets[$0.scope] != nil && ($0.scope != .largeVideos || isMeasured) }
        if !model.items.isEmpty {
            card("Good places to start", note: nil) {
                VStack(spacing: 0) {
                    NavigationLink(value: Scope.similar) {
                        HStack(spacing: 12) {
                            Image(systemName: "square.stack.3d.up").frame(width: 28)
                            Text("Similar photos")
                            Spacer()
                            Image(systemName: "chevron.right").font(.footnote.bold()).foregroundColor(.subdued)
                        }
                        .foregroundColor(.white).frame(minHeight: 48).contentShape(Rectangle())
                    }
                    .accessibilityIdentifier("insight-similar")
                    ForEach(found, id: \.scope) { place in
                        row(place.title, total: stats.targets[place.scope], scope: place.scope) {
                            Image(systemName: place.icon).frame(width: 28)
                        }
                    }
                }
            }
        }
    }

    /// Keeps the place of a card that needs every size, so nothing jumps when it arrives.
    private func placeholder(_ title: String, rows: Int) -> some View {
        card(title, note: nil) {
            VStack(spacing: 8) {
                ForEach(0..<rows, id: \.self) { _ in
                    HStack(spacing: 14) {
                        RoundedRectangle(cornerRadius: 12, style: .continuous).frame(width: 56, height: 56)
                        RoundedRectangle(cornerRadius: 6).frame(height: 14)
                        RoundedRectangle(cornerRadius: 6).frame(width: 56, height: 14)
                    }
                    .foregroundColor(.white.opacity(0.07))
                }
            }
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("\(title), still measuring")
    }

    private func largest(_ stats: LibraryStats) -> some View {
        // What is in the trash is dealt with already.
        let shown = Array(stats.largest.filter { model.item($0) != nil && !model.isQueued($0) }.prefix(5))
        return card("Largest files", note: nil) {
            VStack(spacing: 8) {
                ForEach(shown, id: \.self) { id in
                    if let item = model.item(id) {
                        Button { model.review(.largest, ids: shown, from: id) } label: { fileRow(item) }
                            .buttonStyle(CardButtonStyle())
                    }
                }
            }
            NavigationLink(value: Scope.largest) {
                Text("See all by size").font(.headline).foregroundColor(.white)
                    .frame(maxWidth: .infinity, minHeight: 46)
                    .background(.white.opacity(0.1), in: RoundedRectangle(cornerRadius: 12, style: .continuous))
            }
            .accessibilityIdentifier("allBySize")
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
            Image(systemName: "chevron.right").font(.footnote.bold()).foregroundColor(.subdued)
        }
        .monospacedDigit()
        .foregroundColor(.white)
    }

    private func heaviestMonths(_ stats: LibraryStats) -> some View {
        let top = Array(stats.largestMonths.prefix(5))
        let most = Double(max(1, top.first?.total.bytes ?? 1))
        return card("Largest months", note: nil) {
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
        return card("Years", note: "Tap a year to open it") {
            Picker("Show", selection: $measure) {
                ForEach(isMeasured ? Measure.allCases : [.items], id: \.self) { Text($0.rawValue) }
            }
            .pickerStyle(.segmented)
            Chart(stats.years, id: \.year) { year in
                BarMark(x: .value("Year", String(year.year)), y: .value(measure.rawValue, value(year)))
                    .foregroundStyle(.white.opacity(year.year == top ? 0.95 : 0.4))
                    .cornerRadius(4)
                    .accessibilityLabel(String(year.year))
                    .accessibilityValue(itemCount(year.total.count))
            }
            .chartXAxis { labels(stats.years.map { String($0.year) }) }
            .chartOverlay { chart in
                GeometryReader { space in
                    // The whole height counts, because a bar can be a few points tall.
                    Rectangle().fill(.clear).contentShape(Rectangle()).onTapGesture { point in
                        guard let plot = chart.plotFrame else { return }
                        let x = point.x - space[plot].origin.x
                        if let name = chart.value(atX: x, as: String.self), let year = Int(name),
                           stats.years.contains(where: { $0.year == year && $0.total.count > 0 }) {
                            path.append(.year(year))
                        }
                    }
                }
                .accessibilityElement()
                .accessibilityLabel("Years")
                .accessibilityIdentifier("yearChart")
                // A tap on a bar needs a finger that can see it.
                .accessibilityActions {
                    ForEach(stats.years.filter { $0.total.count > 0 }.reversed(), id: \.year) { year in
                        Button("Open \(String(year.year)), \(itemCount(year.total.count))") { path.append(.year(year.year)) }
                    }
                }
            }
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
        let step = max(1, Int((Double(all.count) / 7).rounded(.up)))
        let shown = stride(from: step / 2, to: all.count, by: step).map { all[$0] }
        return AxisMarks(values: shown) { value in
            // iOS 27 goes through every year, whatever it was asked for.
            if let year = value.as(String.self), shown.contains(year) {
                // At its natural width, since the last label would otherwise be cut off.
                AxisValueLabel { Text(year).fixedSize() }.foregroundStyle(Color.subdued)
            }
        }
    }

    @ViewBuilder private func records(_ stats: LibraryStats) -> some View {
        if stats.busiestDay != nil || stats.longestVideo != nil {
            card("Worth a look", note: nil) {
                VStack(spacing: 0) {
                    if let busiest = stats.busiestDay {
                        NavigationLink(value: Scope.day(busiest.month, busiest.day)) {
                            fact("Busiest day", "\(busiest.month.dayText(busiest.day)), \(itemCount(busiest.count))")
                        }
                    }
                    if let longest = stats.longestVideo, let item = model.item(longest.id) {
                        Button { model.review(.longestVideos, from: item.id) } label: {
                            fact("Longest video", durationText(longest.duration))
                        }
                    }
                }
            }
        }
    }

    private func fact(_ name: String, _ value: String) -> some View {
        HStack(spacing: 10) {
            Text(name).foregroundColor(.subdued)
            Spacer()
            Text(value).monospacedDigit().multilineTextAlignment(.trailing)
            Image(systemName: "chevron.right").font(.footnote.bold()).foregroundColor(.subdued)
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
                // Rather a little smaller than broken inside a word.
                Text(title).multilineTextAlignment(.leading).lineLimit(2).minimumScaleFactor(0.6)
                Spacer(minLength: 4)
                VStack(alignment: .trailing, spacing: 1) {
                    Text((total?.count ?? 0).formatted())
                    if let bytes = total?.bytes, bytes > 0 {
                        Text(sizeText(bytes)).font(.footnote).foregroundColor(.subdued)
                    }
                }
                .monospacedDigit().lineLimit(1).fixedSize()
                Image(systemName: "chevron.right").font(.footnote.bold()).foregroundColor(.subdued)
            }
            .foregroundColor(.white)
            .frame(minHeight: 48)
            .contentShape(Rectangle())
            .dynamicTypeSize(...DynamicTypeSize.accessibility1)
        }
        .accessibilityIdentifier("insight-\(title)")
    }

    /// What making videos smaller has brought. Counted once the original is deleted, because before that
    /// both take up space. Never part of the deleted items below.
    @ViewBuilder private var saved: some View {
        let done = model.shrunk
        let waiting = model.shrunkWaiting
        if done.count > 0 || waiting.count > 0 {
            card(done.count > 0 ? "\(sizeText(done.saved)) saved" : "\(sizeText(waiting.bytes)) about to be saved",
                 note: "By making videos and Live Photos smaller") {
                if done.count > 0 {
                    let share = Double(done.saved) / Double(max(1, done.before))
                    VStack(alignment: .leading, spacing: 8) {
                        HStack {
                            Text("\(itemCount(done.count)), \(share.formatted(.percent.precision(.fractionLength(0)))) smaller")
                            Spacer()
                            Text("\(sizeText(done.before)) to \(sizeText(done.before - done.saved))").foregroundColor(.subdued)
                        }
                        .font(.subheadline.monospacedDigit())
                        ProgressLine(done: 1 - share, height: 8)
                    }
                    .accessibilityElement(children: .combine)
                }
                if waiting.count > 0 {
                    Label(done.count > 0
                        ? "\(sizeText(waiting.bytes)) more when you empty the trash"
                        : "Empty the trash to free it. The \(waiting.count == 1 ? "original is" : "originals are") still there.",
                          systemImage: "trash")
                        .font(.footnote.monospacedDigit()).foregroundColor(.subdued)
                }
            }
            .accessibilityIdentifier("savedCard")
        }
    }

    /// Holding it shows how smoothly the cards have moved, to measure that on a real iPhone.
    private var about: some View {
        let info = Bundle.main.infoDictionary
        let version = info?["CFBundleShortVersionString"] as? String ?? ""
        return Text("PhotoChute \(version)")
            .font(.footnote).foregroundColor(.subdued)
            .frame(maxWidth: .infinity, minHeight: 44)
            .contentShape(Rectangle())
            .onLongPressGesture {
                let notes = BackgroundWork.shared.notes
                Presenter.alert(FrameLog.shared.report
                    + (notes.isEmpty ? "" : "\n\nMaking videos smaller after leaving the app:\n" + notes.joined(separator: "\n")))
            }
            .accessibilityIdentifier("version")
    }

    /// Only for an app that was installed with a free Apple ID, or shortly before a longer signature ends.
    @ViewBuilder private var lasting: some View {
        if let expires = watch.expires, let remaining = watch.remaining {
            card("Stops opening \(remaining)", note: expires.formatted(date: .complete, time: .shortened)) {
                Text("An app installed with a free Apple ID works for 7 days. Install PhotoChute again with Sideloadly before then or later. Your progress stays as long as you don't delete the app.")
                    .font(.footnote).foregroundColor(.subdued)
                Toggle("Remind me a day before", isOn: Binding(
                    get: { watch.isReminding }, set: { isOn in Task { await watch.setReminding(isOn) } }))
                    .tint(.kept)
                    .accessibilityIdentifier("remindToggle")
                if let note = watch.note {
                    Text(note).font(.footnote.monospacedDigit()).foregroundColor(.subdued)
                        .accessibilityIdentifier("remindNote")
                }
            }
        }
    }

    private var cleaned: some View {
        card(model.deletedCount == 0 ? "Nothing deleted yet" : "\(itemCount(model.deletedCount)) deleted",
             note: model.deletedBytes > 0 ? "About \(sizeText(model.deletedBytes))" : nil) {
            Text("Deleted items stay in Recently Deleted for about 30 days. The space is free after that, or sooner if you empty it in the Photos app."
                + (free.map { " \(sizeText($0)) are free on this iPhone now." } ?? ""))
                .font(.footnote.monospacedDigit()).foregroundColor(.subdued)
        }
    }

    private func card<Content: View>(
        _ title: String, note: String?, @ViewBuilder content: () -> Content
    ) -> some View {
        VStack(alignment: .leading, spacing: 14) {
            VStack(alignment: .leading, spacing: 2) {
                Text(title).font(.title2.bold().monospacedDigit()).accessibilityAddTraits(.isHeader)
                if let note { Text(note).font(.subheadline.monospacedDigit()).foregroundColor(.subdued) }
            }
            content()
        }
        .padding(18)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Color.surface, in: RoundedRectangle(cornerRadius: 24, style: .continuous))
    }
}
