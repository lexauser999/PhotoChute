import SwiftUI

/// Chooses how much smaller videos should get, or takes the movement out of a Live Photo.
/// The work itself happens in the queue.
struct ShrinkView: View {
    private struct Choice: Identifiable {
        let id: String
        let title: String
        let text: String
        let before: Int64
        let after: Int64
        let items: [Item]
        let work: ShrinkJob.Work
    }

    private enum Phase {
        case loading(Double?)
        /// How many of a large selection have been looked at.
        case counting(Int, Int)
        case choosing([Choice], notes: [String])
        case impossible(String)
    }

    let items: [Item]
    let model: GalleryModel
    var onStart: () -> Void = {}
    @State private var phase = Phase.loading(nil)
    @State private var bytes: Int64?
    @Environment(\.dismiss) private var dismiss

    private var isVideo: Bool { items.first?.info.kind == .video }

    /// For places that aren't SwiftUI.
    @MainActor static func open(_ item: Item, model: GalleryModel) {
        Presenter.front?.present(UIHostingController(rootView: ShrinkView(items: [item], model: model)), animated: true)
    }

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(spacing: 20) {
                    HStack(spacing: 14) {
                        ThumbnailView(asset: items.first?.asset, pixels: 240)
                            .frame(width: 64, height: 64)
                            .clipShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
                        VStack(alignment: .leading, spacing: 3) {
                            Text(items.count == 1 ? items[0].moment : "\(items.count.formatted()) \(isVideo ? "videos" : "Live Photos")")
                                .font(.headline)
                            Text(subtitle).font(.subheadline.monospacedDigit()).foregroundColor(.subdued)
                        }
                        Spacer(minLength: 0)
                    }
                    content
                }
                .padding(20)
            }
            .background(Color.canvas.ignoresSafeArea())
            .foregroundColor(.white)
            .navigationTitle(isVideo ? "Make Smaller" : "Keep Only the Photo")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Close") { dismiss() }.accessibilityIdentifier("closeShrink")
                }
            }
        }
        .preferredColorScheme(.dark)
        .appFont()
        .presentationDetents([.large])
        .task {
            if !isVideo { await lookAtLivePhotos() } else if items.count == 1 { await lookAtOne(items[0]) } else { await lookAtMany() }
        }
    }

    private var subtitle: String {
        let length = isVideo ? durationText(items.reduce(0) { $0 + $1.info.duration }) : items.count == 1 ? "Live Photo" : nil
        return [length, bytes.map(sizeText)].compactMap { $0 }.joined(separator: "  ·  ")
    }

    // MARK: Finding out what is possible

    private func lookAtOne(_ item: Item) async {
        guard !model.shrinks.isBusy(item.id) else {
            phase = .impossible("This video is already being made smaller.")
            return
        }
        guard VideoLibrary.canShrink(item.asset) else {
            phase = .impossible("Slow motion and spatial videos would lose their effect, so they can't be made smaller here.")
            return
        }
        let asset = item.asset
        let isCinematic = asset.mediaSubtypes.contains(.videoCinematic)
        // Nobody should have to wait for a download only to see the choices, so a video
        // that is in iCloud is judged by what the library knows about it.
        let parts = await VideoLibrary.parts(of: [asset])[item.id]
        let movie = await VideoLibrary.movie(of: asset, allowDownload: parts == nil) { value in
            DispatchQueue.main.async { if case .loading = phase { phase = .loading(value) } }
        }
        guard !Task.isCancelled else { return }
        do {
            var facts: VideoFacts?
            if let movie {
                do {
                    facts = try await VideoShrinker.facts(of: movie, bytes: VideoLibrary.bytes(of: movie.url))
                } catch VideoShrinker.Failure.depth where isCinematic {
                    // The finished version is fetched once the work starts.
                }
            }
            if facts == nil, let parts { facts = VideoLibrary.roughFacts(asset, parts, rate: nil) }
            guard var facts else {
                phase = .impossible("The video couldn't be loaded. Check your connection and try again.")
                return
            }
            // An edited or cinematic video is kept twice, and both leave with the original.
            facts.total = max(parts?.total ?? 0, facts.bytes)
            let before = facts.total ?? facts.bytes
            bytes = before
            var notes = Self.usualNotes(model, count: 1)
            if isCinematic {
                notes.insert("The blur stays as it is now, but the focus can't be changed any more in the smaller video.", at: 0)
            } else if parts?.isEdited == true {
                notes.insert("This video was edited. The smaller one looks the same, but can't be turned back to how it was filmed.", at: 0)
            }
            if let old = model.madeFrom(item.id) {
                notes.insert("This one was made smaller before, from \(sizeText(old)). Each time costs a little quality.", at: 0)
            }
            if movie == nil { notes.append("This video is in iCloud. It is loaded first, and the sizes are rough.") }
            phase = .choosing(ShrinkPlan.all(for: facts).map { plan in
                let isSame = plan.width == facts.width
                return Choice(
                    id: plan.level.rawValue, title: Self.title(plan.level),
                    text: !isSame ? "\(min(plan.width, plan.height))p" : plan.level == .light ? "Same resolution" : "Same resolution, less detail",
                    before: before, after: plan.bytes, items: [item], work: .video(plan.level))
            }, notes: notes)
        } catch VideoShrinker.Failure.stereo {
            phase = .impossible("Spatial videos would lose their depth, so they can't be made smaller here.")
        } catch VideoShrinker.Failure.log {
            phase = .impossible("Log videos are made for editing, so they can't be made smaller here.")
        } catch {
            phase = .impossible("This video can't be read. \(error.localizedDescription)")
        }
    }

    /// Reads what each one consists of, and says how far it is if there are many.
    private func partsOf(_ usable: [Item]) async -> [String: VideoLibrary.Parts] {
        let count = usable.count
        return await VideoLibrary.parts(of: usable.map(\.asset)) { done in
            DispatchQueue.main.async { if case .choosing = phase {} else { phase = .counting(done, count) } }
        }
    }

    private func lookAtMany() async {
        // What is in the trash may have a smaller copy already, and leaves anyway.
        let usable = items.filter { VideoLibrary.canShrink($0.asset) && !model.shrinks.isBusy($0.id) && !model.isQueued($0.id) }
        let parts = await partsOf(usable)
        // Twice the frames need more space, so the estimate has to know.
        let rates = await VideoLibrary.frameRates(of: usable.map(\.asset), within: 4)
        guard !Task.isCancelled else { return }
        bytes = parts.values.reduce(0) { $0 + $1.total }
        let found = ShrinkPlan.Level.allCases.compactMap { level -> Choice? in
            // Each video goes only as far as asked. Those that wouldn't get smaller are left alone.
            let plans = usable.compactMap { item -> (Item, Int64, Int64)? in
                guard let part = parts[item.id],
                      let plan = ShrinkPlan.plan(level, for: VideoLibrary.roughFacts(item.asset, part, rate: rates[item.id])) else { return nil }
                return (item, part.total, plan.bytes)
            }
            guard !plans.isEmpty else { return nil }
            return Choice(
                id: level.rawValue, title: Self.title(level),
                text: plans.count == items.count ? "All \(plans.count.formatted()) videos" : "\(plans.count.formatted()) of \(items.count.formatted()) videos",
                before: plans.reduce(0) { $0 + $1.1 }, after: plans.reduce(0) { $0 + $1.2 },
                items: plans.map(\.0), work: .video(level))
        }
        // For videos that are small already, a stronger level can come to the same thing.
        let choices = found.enumerated().filter { index, choice in
            index == 0 || choice.after != found[index - 1].after || choice.items.count != found[index - 1].items.count
        }.map(\.element)
        var notes = Self.usualNotes(model, count: 2)
        notes.append("The sizes are estimates. Videos that are compact already, slow motion and spatial ones are left as they are.")
        // Only those that some choice would really change.
        let touched = choices.map(\.items).max { $0.count < $1.count } ?? []
        let cinematic = touched.filter { $0.asset.mediaSubtypes.contains(.videoCinematic) }.count
        let edited = touched.filter { !$0.asset.mediaSubtypes.contains(.videoCinematic) && parts[$0.id]?.isEdited == true }.count
        if edited > 0 { notes.insert(Self.editNote(edited, of: touched.count, "videos"), at: 0) }
        if cinematic > 0 {
            notes.insert("\(cinematic.formatted()) of \(touched.count.formatted()) videos \(cinematic == 1 ? "is" : "are") cinematic. The blur stays, but the focus can't be changed any more in the smaller ones.", at: 0)
        }
        // The copies need their space before the originals are gone.
        if let least = choices.map(\.after).min(), await !VideoLibrary.hasSpace(for: least / 2) {
            notes.insert("There may not be enough free space for all of them. Those that don't fit are skipped.", at: 0)
        }
        phase = .choosing(choices, notes: notes)
    }

    private static func editNote(_ count: Int, of all: Int, _ name: String) -> String {
        "\(count.formatted()) of \(all.formatted()) \(name) \(count == 1 ? "has" : "have") edits, which become permanent in the \(count == 1 ? "copy" : "copies")."
    }

    private func lookAtLivePhotos() async {
        let usable = items.filter { !model.shrinks.isBusy($0.id) && (items.count == 1 || !model.isQueued($0.id)) }
        guard !usable.isEmpty else {
            phase = .impossible(items.count == 1 ? "This is already being worked on." : "They are in the trash or already being worked on.")
            return
        }
        let parts = await partsOf(usable)
        guard !Task.isCancelled else { return }
        let found = usable.compactMap { item -> (item: Item, before: Int64, after: Int64)? in
            guard let part = parts[item.id], let after = part.shown, after < part.total else { return nil }
            return (item, part.total, after)
        }
        guard !found.isEmpty else {
            phase = .impossible("iOS doesn't tell how large the parts are.")
            return
        }
        let (before, after) = (found.reduce(0) { $0 + $1.before }, found.reduce(0) { $0 + $1.after })
        bytes = before
        let isOne = items.count == 1
        var notes = [isOne
            ? "The photo is copied as it is. Its movement and sound are left out."
            : "The photos are copied as they are. Their movement and sound are left out."]
        let edited = found.filter { parts[$0.item.id]?.isEdited == true }.count
        if edited > 0 {
            notes.append(isOne ? "Your edits are part of the copy. They can't be taken back there, only in the original."
                : Self.editNote(edited, of: found.count, "photos"))
        }
        if await !VideoLibrary.hasSpace(for: after / 2) {
            notes.insert("There may not be enough free space for all of this. What doesn't fit is skipped.", at: 0)
        }
        let count = found.count == items.count ? "All \(found.count.formatted())" : "\(found.count.formatted()) of \(items.count.formatted())"
        phase = .choosing([Choice(
            id: "still", title: isOne ? "Photo without movement" : "Photos without movement",
            text: isOne ? "Same quality" : "\(count), same quality",
            before: before, after: after, items: found.map(\.item), work: .still)],
            notes: notes + Self.usualNotes(model, count: found.count))
    }

    private static func title(_ level: ShrinkPlan.Level) -> String {
        switch level {
        case .light: return "High quality"
        case .balanced: return "Balanced"
        case .strong: return "Smallest"
        }
    }

    private static func usualNotes(_ model: GalleryModel, count: Int) -> [String] {
        let kept = ["Date", "time", "place", "file name", "file type", "favourite"]
            + (VideoLibrary.canCopyNotes ? ["caption", "keywords", "stars"] : []) + (model.isLimited ? [] : ["albums"])
        return [
            "You can keep using PhotoChute while it works. \(kept.dropLast().joined(separator: ", ")) and \(kept.last ?? "") stay the same."
                + (model.isLimited ? " Albums can only be kept with access to all photos." : ""),
            count == 1
                ? "The original then moves to the trash by itself. Both take up space until you empty it."
                : "The originals then move to the trash by themselves. Both take up space until you empty it.",
        ]
    }

    // MARK: Pieces

    @ViewBuilder private var content: some View {
        switch phase {
        case .loading(let value):
            VStack(spacing: 14) {
                if let value { ProgressLine(done: value, height: 6) } else { ProgressView().tint(.white) }
                Text(value == nil ? "Reading" : "Loading from iCloud").foregroundColor(.subdued)
            }
            .frame(maxWidth: .infinity, minHeight: 180)
        case .counting(let done, let all):
            VStack(spacing: 14) {
                ProgressLine(done: Double(done) / Double(max(1, all)), height: 6)
                Text("\(done.formatted()) of \(all.formatted())").monospacedDigit().foregroundColor(.subdued)
            }
            .frame(maxWidth: .infinity, minHeight: 180)
        case .choosing(let choices, let notes):
            if choices.isEmpty {
                note(items.count == 1 ? "This video is already compact" : "These videos are already compact",
                     "Making them smaller would visibly harm them.", icon: "checkmark.circle.fill")
            } else {
                VStack(spacing: 10) { ForEach(choices) { row($0) } }
                VStack(alignment: .leading, spacing: 10) { ForEach(notes, id: \.self) { Text($0) } }
                    .font(.footnote).foregroundColor(.subdued)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
        case .impossible(let text):
            note("Can't make this smaller", text, icon: "exclamationmark.circle")
        }
    }

    private func row(_ choice: Choice) -> some View {
        let saved = 1 - Double(choice.after) / Double(max(1, choice.before))
        return Button {
            Haptics.tick()
            model.shrinks.add(choice.items, choice.work)
            onStart()
            dismiss()
        } label: {
            HStack {
                VStack(alignment: .leading, spacing: 3) {
                    Text(choice.title).font(.headline)
                    Text(choice.text).font(.subheadline).foregroundColor(.subdued)
                }
                Spacer()
                VStack(alignment: .trailing, spacing: 3) {
                    Text("About \(sizeText(choice.after))").font(.headline)
                    Text("\(saved.formatted(.percent.precision(.fractionLength(0)))) smaller")
                        .font(.subheadline).foregroundColor(.subdued)
                }
            }
            .monospacedDigit()
            .padding(.horizontal, 18)
            .padding(.vertical, 10)
            .frame(maxWidth: .infinity, minHeight: 72)
        }
        .buttonStyle(TileButtonStyle())
        .accessibilityElement(children: .combine)
        .accessibilityIdentifier("shrink-\(choice.id)")
    }

    private func note(_ title: String, _ text: String, icon: String) -> some View {
        VStack(spacing: 12) {
            Image(systemName: icon).font(.system(size: 48)).foregroundColor(icon.hasPrefix("check") ? .kept : .subdued)
            Text(title).font(.title2.bold())
            Text(text).foregroundColor(.subdued)
        }
        .multilineTextAlignment(.center)
        .frame(maxWidth: .infinity, minHeight: 220)
        .accessibilityElement(children: .combine)
    }
}

/// A ring that fills up while videos are made smaller. Not there when there is nothing to tell.
struct ShrinkButton: View {
    @ObservedObject var queue: ShrinkQueue
    let onOpenChange: (Bool) -> Void
    @State private var isOpen = false

    init(model: GalleryModel, onOpenChange: @escaping (Bool) -> Void = { _ in }) {
        queue = model.shrinks
        self.onOpenChange = onOpenChange
    }

    var body: some View {
        ZStack {
            if !queue.jobs.isEmpty {
                Button { isOpen = true } label: {
                    ring.frame(width: 44, height: 44).contentShape(Rectangle())
                }
                .accessibilityLabel("Making smaller")
                .accessibilityValue(value)
                .accessibilityIdentifier("shrinks")
            }
        }
        .onChange(of: isOpen) { _, isOpen in onOpenChange(isOpen) }
        // The list stays up when its last video is removed from it.
        .sheet(isPresented: $isOpen, onDismiss: { queue.clearFinished() }) { ShrinkListView(queue: queue) }
    }

    private var hasFailed: Bool { queue.jobs.contains { if case .failed = $0.phase { return true } else { return false } } }

    private var value: String {
        if queue.isRunning { return queue.progress.formatted(.percent.precision(.fractionLength(0))) }
        return hasFailed ? "Not finished" : "Finished"
    }

    @ViewBuilder private var ring: some View {
        if queue.isRunning {
            ZStack {
                Circle().stroke(.white.opacity(0.22), lineWidth: 3)
                Circle().trim(from: 0, to: max(0.03, queue.progress))
                    .stroke(.white, style: StrokeStyle(lineWidth: 3, lineCap: .round))
                    .rotationEffect(.degrees(-90))
                Image(systemName: "arrow.down.right.and.arrow.up.left").font(.system(size: 9, weight: .bold))
            }
            .frame(width: 25, height: 25)
            .foregroundColor(.white)
        } else {
            Image(systemName: hasFailed ? "exclamationmark.circle.fill" : "checkmark.circle.fill")
                .font(.title3).foregroundColor(hasFailed ? .white : .kept)
        }
    }
}

/// Everything that is being made smaller, and what became of it.
struct ShrinkListView: View {
    @ObservedObject var queue: ShrinkQueue
    @AppStorage(BackgroundWork.settingKey) private var worksOutside = true
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(spacing: 10) {
                    ForEach(queue.jobs) { row($0) }
                    if queue.isTooHot {
                        Text("Your iPhone is hot. The next one starts by itself once it has cooled down.")
                            .font(.footnote).foregroundColor(.subdued)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .padding(.top, 6)
                    } else if queue.isRunning {
                        Text(BackgroundWork.isPossible && worksOutside
                            ? "You can leave PhotoChute, and iOS shows the progress. If iOS stops it, the current one starts again when you come back. Closing the app from the app switcher always stops it."
                            : "Keep PhotoChute open. If you leave it, the current one may start again when you come back.")
                            .font(.footnote).foregroundColor(.subdued)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .padding(.top, 6)
                    } else if queue.jobs.isEmpty {
                        EmptyNote(icon: "video", title: "Nothing to do", text: "What you make smaller shows up here.")
                    }
                    if BackgroundWork.isPossible, !queue.jobs.isEmpty {
                        Toggle(isOn: $worksOutside) {
                            VStack(alignment: .leading, spacing: 2) {
                                Text("Go on after leaving the app")
                                Text("On trial. Applies to what you start next.").font(.footnote).foregroundColor(.subdued)
                            }
                        }
                        .tint(.kept)
                        .padding(14)
                        .background(Color.surface, in: RoundedRectangle(cornerRadius: 22, style: .continuous))
                        .padding(.top, 8)
                        .accessibilityIdentifier("worksOutside")
                    }
                }
                .padding(20)
            }
            .background(Color.canvas.ignoresSafeArea())
            .foregroundColor(.white)
            .navigationTitle("Making Smaller")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Close") { dismiss() }.accessibilityIdentifier("closeShrinks")
                }
            }
        }
        .preferredColorScheme(.dark)
        .appFont()
        .presentationDetents([.medium, .large])
    }

    private func row(_ job: ShrinkJob) -> some View {
        HStack(spacing: 14) {
            ThumbnailView(asset: job.item.asset, pixels: 200)
                .frame(width: 56, height: 56)
                .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
            VStack(alignment: .leading, spacing: 5) {
                Text(title(job)).font(.headline.monospacedDigit())
                Text(text(job)).font(.subheadline.monospacedDigit()).foregroundColor(.subdued)
                if !job.isOver {
                    ProgressLine(done: job.progress)
                    SlowNote(phase: job.phase)
                }
            }
            .accessibilityElement(children: .combine)
            .accessibilityIdentifier(isDone(job) ? "shrinkDone" : "shrinkRow")
            Spacer(minLength: 0)
            if job.canStop {
                Button { queue.stop(job.id) } label: {
                    Image(systemName: "xmark").font(.subheadline.bold()).foregroundColor(.subdued)
                        .frame(width: 44, height: 44).contentShape(Rectangle())
                }
                .accessibilityLabel("Stop")
            } else if case .failed = job.phase {
                HStack(spacing: 0) {
                    Button { queue.retry(job) } label: {
                        Image(systemName: "arrow.clockwise").font(.subheadline.bold())
                            .frame(width: 44, height: 44).contentShape(Rectangle())
                    }
                    .accessibilityLabel("Try again")
                    .accessibilityIdentifier("shrinkRetry")
                    Button { queue.dismiss(job.id) } label: {
                        Image(systemName: "xmark").font(.subheadline.bold()).foregroundColor(.subdued)
                            .frame(width: 44, height: 44).contentShape(Rectangle())
                    }
                    .accessibilityLabel("Remove from the list")
                }
            }
        }
        .padding(12)
        .background(Color.surface, in: RoundedRectangle(cornerRadius: 22, style: .continuous))
        .contentShape(Rectangle())
        // Seeing the result is the best way to decide about the original.
        .onTapGesture { look(at: job) }
        .accessibilityAction(named: "Compare with the original") { look(at: job) }
    }

    private func look(at job: ShrinkJob) {
        guard case .done(_, _, let copy?, _) = job.phase, let model = queue.model else { return }
        let isBoth = model.item(job.item.id) != nil
        Viewer.open(isBoth ? [copy, job.item.id] : [copy], at: copy, model: model,
                    labels: isBoth ? [job.work == .still ? "Photo only" : "Smaller", "Original"] : [])
    }

    private func isDone(_ job: ShrinkJob) -> Bool { if case .done = job.phase { return true } else { return false } }

    private func title(_ job: ShrinkJob) -> String {
        switch job.phase {
        case .done(let before, let after, _, _): return "\(sizeText(before)) is now \(sizeText(after))"
        case .failed: return "Not made smaller"
        default: return job.item.moment
        }
    }

    private func text(_ job: ShrinkJob) -> String {
        switch job.phase {
        case .waiting: return "Waiting"
        case .loading(let value): return value == nil ? "Reading" : "Loading from iCloud"
        case .working(let value): return value.formatted(.percent.precision(.fractionLength(0)))
        case .saving: return "Saving"
        case .done(_, _, let copy, let isQueued):
            let place = isQueued ? "The original is in the trash." : "The original is still in your library."
            return copy == nil ? place : "\(place) Tap to compare."
        case .failed(let text): return text
        }
    }
}

/// iOS sometimes stays silent. Then it helps to know what to do.
private struct SlowNote: View {
    let phase: ShrinkJob.Phase
    @State private var isSlow = false

    var body: some View {
        ZStack {
            if isSlow {
                Text("Still waiting for iOS. If nothing happens, reopen PhotoChute. Your original is untouched.")
                    .font(.footnote).foregroundColor(.subdued).fixedSize(horizontal: false, vertical: true)
            }
        }
        .task(id: phase) {
            isSlow = false
            guard phase == .loading(nil) || phase == .saving else { return }
            try? await Task.sleep(nanoseconds: 20_000_000_000)
            if !Task.isCancelled { isSlow = true }
        }
    }
}
