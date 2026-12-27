import AVFoundation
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
        let work: ShrinkWork
        var isSuggested = false
    }

    private enum Phase {
        case loading(Double?)
        /// Short pieces are being tried.
        case trying(Double)
        /// How many of a large selection have been looked at.
        case counting(Int, Int)
        case choosing([Choice], notes: [String])
        /// The original and its smaller copy are both there.
        case pair(original: Item, copy: Item)
        case compact(String)
        case impossible(String)
    }

    let items: [Item]
    let model: GalleryModel
    var onStart: () -> Void = {}
    @State private var phase = Phase.loading(nil)
    @State private var bytes: Int64?
    /// What was tried, to look at it.
    @State private var trial: VideoTrial?
    @State private var folder: URL?
    @State private var isComparing = false
    /// It is in iCloud. Nobody should have to wait for a download only to see the choices.
    @State private var canLoad = false
    @State private var loads = false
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
            .navigationTitle(title)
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
        .task(id: loads) {
            if items.count == 1, let pair = model.pair(items[0].id), !model.shrinks.isBusy(pair.original.id) {
                phase = .pair(original: pair.original, copy: pair.copy)
            } else if !isVideo { await lookAtLivePhotos() } else if items.count == 1 { await lookAtOne(items[0]) } else { await lookAtMany() }
        }
        .fullScreenCover(isPresented: $isComparing) { comparison }
        .onDisappear {
            // The comparison covers this page, which is no reason to throw its pieces away.
            guard !isComparing, let folder else { return }
            try? FileManager.default.removeItem(at: folder)
        }
    }

    private var title: String {
        if case .pair = phase { return "Original and Copy" }
        return isVideo ? "Make Smaller" : "Keep Only the Photo"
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
        phase = .loading(nil)
        canLoad = false
        let parts = await VideoLibrary.parts(of: [asset])[item.id]
        bytes = parts?.total
        do {
            let movie = try await VideoLibrary.movie(of: asset, allowDownload: loads || parts == nil) { value in
                DispatchQueue.main.async { if case .loading = phase { phase = .loading(value) } }
            }
            guard !Task.isCancelled else { return }
            if movie == nil, !loads, let parts, !asset.mediaSubtypes.contains(.videoCinematic) || model.videos.isAway(item) {
                // Judged by what the library knows about it. The queue tries it out before it changes anything.
                canLoad = true
                let facts = VideoLibrary.roughFacts(asset, parts, rate: nil)
                let check = model.videos.check(of: item)
                show(check?.plans(for: facts) ?? ShrinkPlan.usual(for: facts), item, facts, parts)
                return
            }
            let source = try await VideoLibrary.source(movie, of: asset)
            defer { source.clear() }
            var facts = source.facts
            // An edited or cinematic video is kept twice, and both leave with the original.
            facts.total = max(parts?.total ?? 0, facts.bytes)
            bytes = facts.whole
            phase = .trying(0)
            let folder = try VideoLibrary.temporaryFolder()
            self.folder = folder
            let trial = try await VideoTrial.run(source.movie, facts: facts, goals: Goal.allCases, in: folder) { value in
                DispatchQueue.main.async { if case .trying(let old) = phase, value > old { phase = .trying(value) } }
            }
            guard !Task.isCancelled else { return }
            // A finished cinematic video is only there for as long as this takes, so its pieces can't be shown later.
            self.trial = source.isTemporary ? nil : trial
            model.videos.setCheck(trial.check, facts: facts, for: item)
            show(trial.check.plans(for: facts), item, facts, parts)
        } catch {
            guard !Task.isCancelled else { return }
            phase = .impossible(Self.explain(error))
        }
    }

    private static func explain(_ error: Error) -> String {
        switch error {
        case VideoShrinker.Failure.stereo: return "Spatial videos would lose their depth, so they can't be made smaller here."
        case VideoShrinker.Failure.log: return "Log videos are made for editing, so they can't be made smaller here."
        case VideoShrinker.Failure.depth: return "iOS only hands over the version without the blur, so this one can't be made smaller."
        case VideoShrinker.Failure.noPicture: return "There is no picture in this file."
        case VideoShrinker.Failure.incomplete: return "A part of this video can't be read, so it is better to leave it alone."
        default: return plainText(error)
        }
    }

    private func show(_ plans: [ShrinkPlan], _ item: Item, _ facts: VideoFacts, _ parts: VideoLibrary.Parts?) {
        let suggested = plans.first { $0.goal == .smaller } ?? plans.first
        var choices = plans.map { plan in
            Choice(
                id: plan.goal.rawValue, title: plan.goal.title, text: Self.describe(plan, facts), before: facts.whole, after: plan.bytes,
                items: [item], work: .video(plan.goal, plan.score.map {
                    .init(goal: plan.goal, base: plan.base, score: $0, rate: plan.pictureRate(facts))
                }), isSuggested: plan.goal == suggested?.goal)
        }
        let isCinematic = item.asset.mediaSubtypes.contains(.videoCinematic)
        // What an edit left over can be most of it, and can go without making anything again.
        if let parts, let shown = parts.shown, parts.isEdited || isCinematic,
           Double(shown) <= (1 - ShrinkPlan.leastSaving) * Double(parts.total) {
            choices.insert(Choice(
                id: "visible", title: "Only what you see", text: "Same quality, without the version before the edit",
                before: parts.total, after: shown, items: [item], work: .visible, isSuggested: choices.isEmpty), at: 0)
        }
        guard !choices.isEmpty else {
            phase = .compact(canLoad
                ? "For its length and resolution, there is hardly anything to save."
                : "Even the gentlest way of making it smaller would show or hardly save anything, so it is best left as it is.")
            return
        }
        var notes: [String] = []
        if let old = model.madeFrom(item.id) {
            notes.append("This one was made smaller before, from \(sizeText(old)). Each time costs a little quality.")
        }
        if facts.losses.contains(.proRes) {
            notes.append("This is a ProRes video, made for editing. The smaller one looks the same, but leaves less room for changing its colours later.")
        }
        if facts.losses.contains(.texts) { notes.append("Its subtitles or chapters would be missing in the smaller one.") }
        if isCinematic {
            notes.append("The blur stays as it is now, but the focus can't be changed any more in the smaller video.")
        } else if parts?.isEdited == true {
            notes.append("This video was edited. The smaller one looks the same, but can't be turned back to how it was filmed.")
        }
        if canLoad {
            notes.append("This video is in iCloud, so these sizes are rough. It is loaded and tried first. If it would look worse than it says here, nothing is changed.")
        } else {
            notes.append("This comes from trying short pieces of your video. The finished one is compared with the original as well, and thrown away if it looks worse than it says here.")
        }
        phase = .choosing(choices, notes: notes + Self.usualNotes(model, count: 1))
    }

    /// What it will look like, as honestly as possible.
    private static func describe(_ plan: ShrinkPlan, _ facts: VideoFacts) -> String {
        let look: String
        if let score = plan.score {
            look = Look(score: score).title
        } else {
            switch plan.goal {
            case .best: look = "Looks the same"
            case .smaller: look = "May be slightly softer"
            case .hd: look = "Softer than now"
            }
        }
        let side = facts.shortSide
        let size = plan.goal == .hd ? "1080p instead of \(side >= 2000 && side <= 2200 ? "4K" : "\(side)p")"
            : side >= 2000 && side <= 2200 ? "keeps 4K" : "same resolution"
        return look + ", " + size
    }

    /// Reads what each one consists of, and says how far it is if there are many.
    private func partsOf(_ usable: [Item]) async -> [String: VideoLibrary.Parts] {
        let count = usable.count
        return await VideoLibrary.parts(of: usable.map(\.asset)) { done in
            DispatchQueue.main.async { if case .choosing = phase {} else { phase = .counting(done, count) } }
        }
    }

    private func lookAtMany() async {
        // What is in the trash may have a smaller copy already, and leaves anyway. Copies aren't made smaller again.
        let usable = items.filter {
            VideoLibrary.canShrink($0.asset) && !model.shrinks.isBusy($0.id) && !model.isQueued($0.id)
                && model.madeFrom($0.id) == nil && !model.hasSmallerCopy($0.id)
        }
        let parts = await partsOf(usable)
        await model.videos.look(at: usable, within: 12)
        guard !Task.isCancelled else { return }
        bytes = parts.values.reduce(0) { $0 + $1.total }
        let choices = [Goal.best, .smaller].compactMap { goal -> Choice? in
            let plans = usable.compactMap { item -> (Item, Int64, Int64)? in
                guard let facts = model.videos.facts(of: item) else { return nil }
                let all = model.videos.check(of: item)?.plans(for: facts) ?? ShrinkPlan.usual(for: facts)
                // One that looks the same is as good as one that may be softer.
                guard let plan = all.first(where: { $0.goal == goal }) ?? (goal == .smaller ? all.first { $0.goal == .best } : nil) else { return nil }
                return (item, facts.whole, plan.bytes)
            }
            guard !plans.isEmpty else { return nil }
            let count = plans.count == items.count
                ? (plans.count == 2 ? "both videos" : "all \(plans.count.formatted()) videos") : "\(plans.count.formatted()) of \(items.count.formatted()) videos"
            return Choice(
                id: goal.rawValue, title: goal.title,
                text: (goal == .best ? "Look the same, " : "May be slightly softer, ") + count,
                before: plans.reduce(0) { $0 + $1.1 }, after: plans.reduce(0) { $0 + $1.2 },
                items: plans.map(\.0), work: .video(goal, nil), isSuggested: goal == .smaller)
        }
        guard !choices.isEmpty else {
            phase = .compact("There is hardly anything to save here. Slow motion, spatial videos and those that were made smaller already are left as they are.")
            return
        }
        // Only those that some choice would really change.
        let touched = choices.map(\.items).max { $0.count < $1.count } ?? []
        var notes = ["The sizes are estimates. Each video is tried first and gets as small as it can. Those that would suffer are left as they are, and the list says which."]
        let away = touched.filter { model.videos.isAway($0) }
        if !away.isEmpty {
            let size = away.reduce(Int64(0)) { $0 + (parts[$1.id]?.shown ?? 0) }
            notes.append("\(away.count.formatted()) of them \(away.count == 1 ? "is" : "are") in iCloud, so about \(sizeText(size)) \(size > 0 ? "has" : "have") to be loaded.")
        }
        let cinematic = touched.filter { $0.asset.mediaSubtypes.contains(.videoCinematic) }.count
        let edited = touched.filter { !$0.asset.mediaSubtypes.contains(.videoCinematic) && parts[$0.id]?.isEdited == true }.count
        if cinematic > 0 {
            notes.append("\(cinematic.formatted()) of \(touched.count.formatted()) videos \(cinematic == 1 ? "is" : "are") cinematic. The blur stays, but the focus can't be changed any more in the smaller ones.")
        }
        if edited > 0 { notes.append(Self.editNote(edited, of: touched.count, "videos")) }
        // The copies need their space before the originals are gone.
        if let least = choices.map(\.after).min(), await !VideoLibrary.hasSpace(for: least / 2) {
            notes.insert("There isn't enough free space for all of them at once. It stops when the iPhone is full, and goes on once you have emptied the trash.", at: 0)
        }
        phase = .choosing(choices, notes: notes + Self.usualNotes(model, count: 2))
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
            notes.insert("There isn't enough free space for all of this at once. It stops when the iPhone is full, and goes on once you have emptied the trash.", at: 0)
        }
        let count = found.count == items.count ? "All \(found.count.formatted())" : "\(found.count.formatted()) of \(items.count.formatted())"
        phase = .choosing([Choice(
            id: "still", title: isOne ? "Photo without movement" : "Photos without movement",
            text: isOne ? "Same quality" : "\(count), same quality",
            before: before, after: after, items: found.map(\.item), work: .still)],
            notes: notes + Self.usualNotes(model, count: found.count))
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
            waiting(value, value == nil ? "Reading" : "Loading from iCloud")
        case .trying(let value):
            waiting(value, "Trying short pieces of it, to see how small it can get")
        case .counting(let done, let all):
            waiting(Double(done) / Double(max(1, all)), "\(done.formatted()) of \(all.formatted())")
        case .choosing(let choices, let notes):
            VStack(spacing: 10) {
                ForEach(choices) { row($0) }
                if !pieces.isEmpty {
                    wide("Compare them with the original", icon: "rectangle.split.2x1", id: "comparePieces") { isComparing = true }
                } else if canLoad {
                    wide("Load it and look first", icon: "icloud.and.arrow.down", id: "loadFirst") { loads = true }
                }
            }
            VStack(alignment: .leading, spacing: 10) { ForEach(notes, id: \.self) { Text($0) } }
                .font(.footnote).foregroundColor(.subdued)
                .frame(maxWidth: .infinity, alignment: .leading)
        case .pair(let original, let copy): both(original, copy)
        case .compact(let text):
            note(items.count == 1 ? "Already compact" : "These are already compact", text, icon: "checkmark.circle.fill")
            if canLoad { wide("Load it and look first", icon: "icloud.and.arrow.down", id: "loadFirst") { loads = true } }
        case .impossible(let text):
            note("Can't make this smaller", text, icon: "exclamationmark.circle")
        }
    }

    private func waiting(_ value: Double?, _ text: String) -> some View {
        VStack(spacing: 14) {
            if let value { ProgressLine(done: value, height: 6) } else { ProgressView().tint(.white) }
            Text(text).monospacedDigit().foregroundColor(.subdued).multilineTextAlignment(.center)
        }
        .frame(maxWidth: .infinity, minHeight: 180)
        .accessibilityElement(children: .combine)
        .accessibilityIdentifier("shrinkWaiting")
    }

    private func row(_ choice: Choice) -> some View {
        let saved = 1 - Double(choice.after) / Double(max(1, choice.before))
        return Button { start(choice.items, choice.work) } label: {
            HStack {
                VStack(alignment: .leading, spacing: 3) {
                    HStack(spacing: 8) {
                        Text(choice.title).font(.headline)
                        if choice.isSuggested {
                            Text("Suggested").font(.caption2.bold()).foregroundColor(.ink)
                                .padding(.horizontal, 7).padding(.vertical, 2).background(Color.kept, in: Capsule())
                        }
                    }
                    Text(choice.text).font(.subheadline).foregroundColor(.subdued).multilineTextAlignment(.leading)
                }
                Spacer()
                VStack(alignment: .trailing, spacing: 3) {
                    // One choice may fit fewer of them than another, so the sizes afterwards can't be compared.
                    Text(items.count > 1 ? "Saves ~\(sizeText(choice.before - choice.after))" : "About \(sizeText(choice.after))")
                        .font(.headline)
                    Text(items.count > 1 ? "of \(sizeText(choice.before))"
                        : "\(saved.formatted(.percent.precision(.fractionLength(0)))) smaller")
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

    private func start(_ items: [Item], _ work: ShrinkWork, replaces: @escaping (Item) -> String? = { _ in nil }) {
        Haptics.tick()
        model.shrinks.add(items, work, replaces: replaces)
        onStart()
        dismiss()
    }

    private func wide(_ title: String, icon: String, id: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Label(title, systemImage: icon).font(.headline).foregroundColor(.white).lineLimit(1).minimumScaleFactor(0.7)
                .padding(.horizontal, 12).frame(maxWidth: .infinity, minHeight: 52)
        }
        .buttonStyle(TileButtonStyle(fill: .white.opacity(0.1)))
        .accessibilityIdentifier(id)
    }

    private var pieces: [PieceView.Choice] {
        guard let trial, case .choosing(let choices, _) = phase else { return [] }
        return choices.compactMap { choice in
            Goal(rawValue: choice.id).flatMap { trial.copies[$0] }.map {
                PieceView.Choice(id: choice.id, title: choice.title, text: choice.text, url: $0)
            }
        }
    }

    @ViewBuilder private var comparison: some View {
        if let trial, !pieces.isEmpty {
            PieceView(original: trial.original, choices: pieces, index: max(0, pieces.firstIndex { $0.id == Goal.smaller.rawValue } ?? 0))
        }
    }

    // MARK: Original and copy

    @ViewBuilder private func both(_ original: Item, _ copy: Item) -> some View {
        let isTrashed = model.isQueued(original.id)
        let sides = [original, copy].map { min($0.asset.pixelWidth, $0.asset.pixelHeight) }
        VStack(spacing: 10) {
            version("Smaller copy", copy, "In your library", id: "pairCopy")
            version("Original", original, isTrashed ? "In the trash until you empty it" : "In your library", id: "pairOriginal")
            wide("Compare", icon: "rectangle.on.rectangle", id: "pairCompare") { ShrinkListView.compare(original, copy, model) }
            if original.info.kind == .video, sides[1] <= 720, sides[0] > 730 {
                wide("Make a better copy", icon: "sparkles", id: "pairBetter") {
                    start([original], .video(.smaller, nil)) { _ in copy.id }
                }
            }
            wide("Use the original again", icon: "arrow.uturn.backward", id: "pairOriginalAgain") {
                guard model.useOriginal(original.id) != nil else { return }
                Haptics.tick()
                dismiss()
                model.shrinks.finished.send("The original is back. Its smaller copy is in the trash.")
            }
        }
        Text("Using the original again puts the smaller copy in the trash. Nothing is deleted before you empty it.")
            .font(.footnote).foregroundColor(.subdued)
            .frame(maxWidth: .infinity, alignment: .leading)
    }

    private func version(_ title: String, _ item: Item, _ text: String, id: String) -> some View {
        HStack {
            VStack(alignment: .leading, spacing: 3) {
                Text(title).font(.headline)
                Text(text).font(.subheadline).foregroundColor(.subdued)
            }
            Spacer()
            VStack(alignment: .trailing, spacing: 3) {
                FileSizeText(item: item).font(.headline)
                Text("\(item.asset.pixelWidth) × \(item.asset.pixelHeight)").font(.subheadline).foregroundColor(.subdued)
            }
        }
        .monospacedDigit()
        .padding(.horizontal, 18).padding(.vertical, 10)
        .frame(maxWidth: .infinity, minHeight: 72)
        .background(Color.surface, in: RoundedRectangle(cornerRadius: 18, style: .continuous))
        .accessibilityElement(children: .combine)
        .accessibilityIdentifier(id)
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
        .accessibilityIdentifier("shrinkNote")
    }
}

extension Goal {
    var title: String {
        switch self {
        case .best: return "Best quality"
        case .smaller: return "Smaller"
        case .hd: return "1080p"
        }
    }
}

extension Look {
    var title: String {
        switch self {
        case .same: return "Looks the same"
        case .slightlySofter: return "Slightly softer"
        case .softer: return "Clearly softer"
        }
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

    private var hasFailed: Bool { queue.jobs.contains(where: \.isFailed) }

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
    @State private var isStopping = false
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            ScrollView {
                // There can be hundreds.
                LazyVStack(spacing: 10) {
                    if !queue.jobs.isEmpty { overview }
                    ForEach(queue.jobs) { row($0) }
                    if queue.jobs.isEmpty {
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
                ToolbarItem(placement: .primaryAction) {
                    if queue.jobs.contains(where: \.canStop) {
                        Button("Stop All") { isStopping = true }.accessibilityIdentifier("stopShrinks")
                    } else if queue.jobs.filter(\.isFailed).count > 1 {
                        Button("Try All Again") { queue.retryAll() }.accessibilityIdentifier("retryShrinks")
                    }
                }
            }
            .confirmationDialog("Stop making videos smaller?", isPresented: $isStopping, titleVisibility: .visible) {
                Button("Stop All", role: .destructive) { queue.stopAll() }.accessibilityIdentifier("confirmStop")
                Button("Go On", role: .cancel) {}
            } message: {
                Text("What is finished stays. The others are left as they are.")
            }
        }
        .preferredColorScheme(.dark)
        .appFont()
        .presentationDetents([.medium, .large])
    }

    /// How far everything is, and what someone should know meanwhile.
    @ViewBuilder private var overview: some View {
        let open = queue.jobs.filter { !$0.isOver }.count
        VStack(alignment: .leading, spacing: 8) {
            if open > 0 {
                HStack {
                    Text(open == 1 ? "1 left" : "\(open.formatted()) left").font(.headline)
                    Spacer()
                    if let seconds = queue.secondsLeft { Text(Self.timeText(seconds)).font(.subheadline).foregroundColor(.subdued) }
                }
                .monospacedDigit()
                .accessibilityElement(children: .combine)
                .accessibilityIdentifier("shrinkOverview")
            }
            if let hint {
                Text(hint).font(.footnote).foregroundColor(.subdued).fixedSize(horizontal: false, vertical: true)
                    .accessibilityIdentifier("shrinkHint")
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.bottom, open > 0 || hint != nil ? 6 : 0)
    }

    private var hint: String? {
        if queue.isFull { return "Your iPhone is full. Empty the trash to go on, and the rest starts by itself." }
        if queue.isTooHot { return "Your iPhone is hot. The next one starts by itself once it has cooled down." }
        guard queue.isRunning else { return nil }
        return BackgroundWork.isPossible && worksOutside
            ? "You can leave PhotoChute, and iOS shows the progress. If iOS stops it, the current one starts again when you come back. Closing the app from the app switcher always stops it."
            : "Keep PhotoChute open. If you leave it, the current one may start again when you come back."
    }

    static func timeText(_ seconds: Double) -> String {
        guard seconds >= 90 else { return "About a minute left" }
        let minutes = Int((seconds / 60).rounded())
        if minutes < 60 { return "About \(minutes) minutes left" }
        let hours = (seconds / 1800).rounded() / 2
        return hours == 1 ? "About an hour left" : "About \(hours.formatted()) hours left"
    }

    private func row(_ job: ShrinkJob) -> some View {
        HStack(spacing: 14) {
            ThumbnailView(asset: job.item.asset, pixels: 200)
                .frame(width: 56, height: 56)
                .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
            VStack(alignment: .leading, spacing: 5) {
                Text(title(job)).font(.headline.monospacedDigit())
                Text(text(job)).font(.subheadline.monospacedDigit()).foregroundColor(.subdued)
                    .fixedSize(horizontal: false, vertical: true)
                if !job.isOver, job.phase != .waiting { ProgressLine(done: job.progress) }
            }
            .accessibilityElement(children: .combine)
            .accessibilityIdentifier(id(job))
            Spacer(minLength: 0)
            if job.canStop {
                Button { queue.stop(job.id) } label: {
                    Image(systemName: "xmark").font(.subheadline.bold()).foregroundColor(.subdued)
                        .frame(width: 44, height: 44).contentShape(Rectangle())
                }
                .accessibilityLabel("Stop")
            } else if job.isFailed {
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
                    .accessibilityIdentifier("shrinkRemove")
                }
            }
        }
        .padding(12)
        .background(Color.surface, in: RoundedRectangle(cornerRadius: 22, style: .continuous))
        .contentShape(Rectangle())
        // Seeing the result is the best way to decide about the original.
        .onTapGesture { look(at: job) }
        .accessibilityAction(named: "Look at it") { look(at: job) }
    }

    private func id(_ job: ShrinkJob) -> String {
        switch job.phase {
        case .done: return "shrinkDone"
        case .left: return "shrinkLeft"
        case .failed: return "shrinkFailed"
        default: return "shrinkRow"
        }
    }

    private func look(at job: ShrinkJob) {
        guard let model = queue.model else { return }
        if case .done(_, _, let copy?, _) = job.phase, let copy = model.item(copy) {
            guard let original = model.item(job.item.id) else { return Viewer.open([copy.id], at: copy.id, model: model) }
            Self.compare(original, copy, model)
        } else if model.item(job.item.id) != nil {
            Viewer.open([job.item.id], at: job.item.id, model: model)
        }
    }

    @MainActor static func compare(_ original: Item, _ copy: Item, _ model: GalleryModel) {
        Viewer.open(
            [copy.id, original.id], at: copy.id, model: model,
            labels: [original.info.kind == .livePhoto ? "Photo only" : "Smaller", "Original"])
    }

    private func title(_ job: ShrinkJob) -> String {
        if case .done(let before, let after, _, _) = job.phase { return "\(sizeText(before)) is now \(sizeText(after))" }
        return job.item.moment
    }

    private func text(_ job: ShrinkJob) -> String {
        switch job.phase {
        case .waiting: return queue.isFull ? "Waiting for free space" : "Waiting"
        case .loading(let value): return value == nil ? "Reading" : "Loading from iCloud"
        case .checking: return "Trying short pieces"
        case .working(let value): return "Making it smaller, \(value.formatted(.percent.precision(.fractionLength(0))))"
        case .comparing: return "Comparing with the original"
        case .saving: return "Saving"
        case .done(_, _, let copy, let isQueued):
            let place = isQueued ? "The original is in the trash." : "The original is still in your library."
            return copy == nil ? place : "\(place) Tap to compare."
        case .left(let text): return "Left as it is. \(text)"
        case .failed(let text): return text
        }
    }
}
