import SwiftUI

/// Chooses how much smaller a video should get. The work itself happens in the queue.
struct ShrinkView: View {
    private enum Phase {
        case loading(Double?)
        case choosing(VideoFacts, [ShrinkPlan], isInCloud: Bool)
        case impossible(String)
    }

    let item: Item
    let model: GalleryModel
    @State private var phase = Phase.loading(nil)
    @Environment(\.dismiss) private var dismiss

    /// For places that aren't SwiftUI.
    @MainActor static func open(_ item: Item, model: GalleryModel) {
        Presenter.front?.present(UIHostingController(rootView: ShrinkView(item: item, model: model)), animated: true)
    }

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(spacing: 20) {
                    HStack(spacing: 14) {
                        ThumbnailView(asset: item.asset, pixels: 240)
                            .frame(width: 64, height: 64)
                            .clipShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
                        VStack(alignment: .leading, spacing: 3) {
                            Text(item.moment).font(.headline)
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
            .navigationTitle("Make Smaller")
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
        .task { await look() }
    }

    private func look() async {
        guard !model.shrinks.isBusy(item.id) else {
            phase = .impossible("This video is already being made smaller.")
            return
        }
        let asset = item.asset
        if asset.mediaSubtypes.contains(.videoHighFrameRate) || asset.mediaSubtypes.contains(.videoCinematic) {
            phase = .impossible("Slow motion and cinematic videos would lose their effect, so they can't be made smaller here.")
            return
        }
        // Nobody should have to wait for a download only to see the choices, so a video
        // that is in iCloud is judged by what the library knows about it.
        let known = await SizeIndex.shared.sizes(of: [asset])[item.id]
        let movie = await VideoLibrary.movie(of: asset, allowDownload: known == nil) { value in
            DispatchQueue.main.async { if case .loading = phase { phase = .loading(value) } }
        }
        guard !Task.isCancelled else { return }
        do {
            if let movie {
                let facts = try await VideoShrinker.facts(of: movie, bytes: VideoLibrary.bytes(of: movie.url))
                phase = .choosing(facts, ShrinkPlan.all(for: facts), isInCloud: false)
            } else if let known {
                let facts = VideoFacts(
                    width: asset.pixelWidth, height: asset.pixelHeight, framesPerSecond: 30,
                    seconds: asset.duration, bytes: known, otherRate: 200_000)
                phase = .choosing(facts, ShrinkPlan.all(for: facts), isInCloud: true)
            } else {
                phase = .impossible("The video couldn't be loaded. Check your connection and try again.")
            }
        } catch VideoShrinker.Failure.stereo {
            phase = .impossible("Spatial videos would lose their depth, so they can't be made smaller here.")
        } catch {
            phase = .impossible("This video can't be read. \(error.localizedDescription)")
        }
    }

    private var subtitle: String {
        let length = durationText(item.info.duration)
        if case .choosing(let facts, _, _) = phase { return "\(length)  ·  \(sizeText(facts.bytes))" }
        return length
    }

    @ViewBuilder private var content: some View {
        switch phase {
        case .loading(let value):
            VStack(spacing: 14) {
                if let value { ProgressLine(done: value, height: 6) } else { ProgressView().tint(.white) }
                Text(value == nil ? "Reading the video" : "Loading from iCloud").foregroundColor(.subdued)
            }
            .frame(maxWidth: .infinity, minHeight: 180)
        case .choosing(let facts, let plans, let isInCloud):
            if plans.isEmpty {
                note("This video is already compact", "Making it smaller would visibly harm it.", icon: "checkmark.circle.fill")
            } else {
                VStack(spacing: 10) { ForEach(plans) { row(facts, $0) } }
                VStack(alignment: .leading, spacing: 10) {
                    Text("You can keep using PhotoChute while it works. Date, time, place, file name, file type, albums and favourite stay the same.")
                    Text("The original then moves to the trash by itself. Both take up space until you empty it.")
                    if isInCloud { Text("This video is in iCloud. It is loaded first, and the sizes are rough.") }
                }
                .font(.footnote).foregroundColor(.subdued)
                .frame(maxWidth: .infinity, alignment: .leading)
            }
        case .impossible(let text):
            note("Can't make this smaller", text, icon: "exclamationmark.circle")
        }
    }

    private func row(_ facts: VideoFacts, _ plan: ShrinkPlan) -> some View {
        let title: String
        switch plan.level {
        case .light: title = "High quality"
        case .balanced: title = "Balanced"
        case .strong: title = "Smallest"
        }
        let size = plan.width == facts.width ? "Same resolution" : "\(min(plan.width, plan.height))p"
        let saved = 1 - Double(plan.bytes) / Double(max(1, facts.bytes))
        return Button {
            Haptics.tick()
            model.shrinks.add(item, plan.level)
            dismiss()
        } label: {
            HStack {
                VStack(alignment: .leading, spacing: 3) {
                    Text(title).font(.headline)
                    Text(size).font(.subheadline).foregroundColor(.subdued)
                }
                Spacer()
                VStack(alignment: .trailing, spacing: 3) {
                    Text("About \(sizeText(plan.bytes))").font(.headline)
                    Text("\(saved.formatted(.percent.precision(.fractionLength(0)))) smaller")
                        .font(.subheadline).foregroundColor(.subdued)
                }
            }
            .monospacedDigit()
            .padding(.horizontal, 18)
            .frame(maxWidth: .infinity, minHeight: 72)
        }
        .buttonStyle(TileButtonStyle())
        .accessibilityElement(children: .combine)
        .accessibilityIdentifier("shrink-\(plan.level.rawValue)")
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
    @State private var isOpen = false

    init(model: GalleryModel) { queue = model.shrinks }

    var body: some View {
        ZStack {
            if !queue.jobs.isEmpty {
                Button { isOpen = true } label: {
                    ring.frame(width: 44, height: 44).contentShape(Rectangle())
                }
                .accessibilityLabel("Smaller videos")
                .accessibilityValue(value)
                .accessibilityIdentifier("shrinks")
            }
        }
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
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(spacing: 10) {
                    ForEach(queue.jobs) { row($0) }
                    if queue.isRunning {
                        Text("Keep PhotoChute open. If you leave it, the current video may start again when you come back.")
                            .font(.footnote).foregroundColor(.subdued)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .padding(.top, 6)
                    } else if queue.jobs.isEmpty {
                        EmptyNote(icon: "video", title: "Nothing to do", text: "Videos you make smaller show up here.")
                    }
                }
                .padding(20)
            }
            .background(Color.canvas.ignoresSafeArea())
            .foregroundColor(.white)
            .navigationTitle("Smaller Videos")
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
                if !job.isOver { ProgressLine(done: job.progress) }
            }
            .accessibilityElement(children: .combine)
            .accessibilityIdentifier(isDone(job) ? "shrinkDone" : "shrinkRow")
            Spacer(minLength: 0)
            if !job.isOver {
                Button { queue.stop(job.id) } label: {
                    Image(systemName: "xmark").font(.subheadline.bold()).foregroundColor(.subdued)
                        .frame(width: 44, height: 44).contentShape(Rectangle())
                }
                .accessibilityLabel("Stop")
            }
        }
        .padding(12)
        .background(Color.surface, in: RoundedRectangle(cornerRadius: 22, style: .continuous))
    }

    private func isDone(_ job: ShrinkJob) -> Bool { if case .done = job.phase { return true } else { return false } }

    private func title(_ job: ShrinkJob) -> String {
        switch job.phase {
        case .done(let before, let after): return "\(sizeText(before)) is now \(sizeText(after))"
        case .failed: return "Not made smaller"
        default: return job.item.moment
        }
    }

    private func text(_ job: ShrinkJob) -> String {
        switch job.phase {
        case .waiting: return "Waiting"
        case .loading(let value): return value == nil ? "Reading the video" : "Loading from iCloud"
        case .working(let value): return value.formatted(.percent.precision(.fractionLength(0)))
        case .saving: return "Saving"
        case .done: return "The original is in the trash"
        case .failed(let text): return text
        }
    }
}
