import SwiftUI

/// Reviewing one item at a time.
struct DeckView: View {
    @ObservedObject var model: GalleryModel
    @StateObject private var parts = Parts()
    @State private var toast: Toast?
    @State private var sheet: Sheet?
    @State private var burst: Item?
    /// Explains the gestures until they have been used a few times.
    @AppStorage("swipesMade") private var swipesMade = 0
    @Environment(\.scenePhase) private var scenePhase

    /// Created once and kept. Not observed here, so playback never redraws the deck.
    private final class Parts: ObservableObject {
        let media: MediaController
        let stage: StageHandle
        let arm: Arm
        @MainActor init() {
            media = MediaController()
            stage = StageHandle()
            arm = Arm()
        }
    }

    /// What letting go would do. Only the buttons watch this.
    final class Arm: ObservableObject { @Published var decision: Decision? }

    private enum Sheet: Identifiable {
        case gallery, month(Month), info(Item), shrink(Item), albums(Item), chute

        var id: String {
            switch self {
            case .gallery: return "gallery"
            case .month: return "month"
            case .info: return "info"
            case .shrink: return "shrink"
            case .albums: return "albums"
            case .chute: return "chute"
            }
        }
    }

    var body: some View {
        // Stays filled in while the cover slides away.
        let deck = model.deck ?? Deck(scope: .all, ids: [], isSkipped: { _ in false })
        let current = model.item(deck.current)
        VStack(spacing: 12) {
            header(deck)
            // Everything around the card keeps its height. If the card changed size with every photo,
            // it would jump while the next one slides in.
            if let shown = current ?? model.item(deck.last) {
                details(shown, deck).opacity(current == nil ? 0 : 1).accessibilityHidden(current == nil)
            }
            ZStack {
                if current == nil, model.deck != nil { finished(deck) }
                CardStage(
                    front: model.upcoming(),
                    previous: model.previous,
                    handle: parts.stage,
                    canDecide: { model.canDecide($0, $1) },
                    onDecide: decide,
                    onBack: { model.goBack() },
                    onUndo: undo,
                    onTap: open,
                    onArm: { decision in DispatchQueue.main.async { parts.arm.decision = decision } },
                    // Called while views update, so publishing has to wait.
                    onTopChange: { _ in Task { @MainActor in play() } }
                )
                .allowsHitTesting(current != nil)
                .accessibilityHidden(current == nil)
                VStack {
                    Spacer()
                    if toast != nil {
                        ToastView(toast: $toast)
                    } else if !deck.hasMoved, !deck.startsAtChoice, current != nil, model.resumePoint != nil {
                        Button { model.continueOpen() } label: {
                            Label("Continue, \(model.openInDeck.formatted()) left", systemImage: "arrow.right")
                                .font(.headline.monospacedDigit()).foregroundColor(.canvas)
                                .padding(.horizontal, 20).frame(minHeight: 48)
                        }
                        .buttonStyle(TileButtonStyle(fill: .white, radius: 24))
                        .shadow(color: .black.opacity(0.4), radius: 10, y: 3)
                        .accessibilityIdentifier("resume")
                    }
                }
                .padding(.bottom, 24)
            }
            .zIndex(1)
            ZStack {
                Color.clear
                if let current {
                    MediaBar(media: parts.media)
                    if swipesMade < 10, current.info.kind == .photo {
                        Text("Left to keep, up for the trash, right to go back")
                            .font(.footnote).foregroundColor(.subdued).lineLimit(1).minimumScaleFactor(0.7)
                    }
                }
            }
            .frame(height: 44)
            .padding(.horizontal, 16)
            controls(deck, current)
        }
        .foregroundColor(.white)
        .background(Color.canvas.ignoresSafeArea())
        .preferredColorScheme(.dark)
        .onAppear {
            let stage = parts.stage
            parts.media.isBusy = { stage.view?.isBusy ?? false }
        }
        .onChange(of: scenePhase) { _, phase in parts.media.pause(phase != .active, for: .background) }
        .onDisappear { parts.media.close() }
        .appFont()
        .onReceive(model.shrinks.finished) { toast = Toast($0) }
        .onChange(of: sheet?.id) { _, id in parts.media.pause(id != nil, for: .covered) }
        .onChange(of: burst?.id) { _, id in parts.media.pause(id != nil, for: .covered) }
        .fullScreenCover(item: $burst) { BurstView(item: $0, model: model) { text, action in
            toast = Toast(text) { model.takeBack(action) }
        } }
        .sheet(item: $sheet) { sheet in
            switch sheet {
            case .gallery:
                JumpSheet(model: model, scope: deck.scope, isDeck: true, current: deck.current) { model.jump(to: $0.id) }
            case .month(let month):
                JumpSheet(model: model, scope: .month(month), current: deck.current) { model.review(.month(month), from: $0.id) }
            case .info(let item): InfoView(item: item, model: model)
            case .shrink(let item): ShrinkView(items: [item], model: model)
            case .albums(let item): AlbumPicker(items: [item], model: model) { toast = Toast($0) }
            case .chute: ChuteView(model: model)
            }
        }
    }

    private func play() {
        let card = parts.stage.view?.topCard
        parts.media.show(card?.item, in: card?.mediaHost, next: model.upcoming().dropFirst().first)
    }

    private func decide(_ decision: Decision, _ item: Item) {
        let wasQueued = model.isQueued(item.id)
        model.swipe(decision, item)
        if swipesMade < 10 { swipesMade += 1 }
        if wasQueued, decision == .keep { toast = Toast("Taken out of the trash") }
    }

    /// The card comes back the way it went: out of the trash, or from the left. Otherwise the deck just goes there.
    private func undo() {
        guard !model.isEmptying, let last = model.deck?.actions.last else { return }
        let item = model.item(last.place)
        func step() -> Item? {
            _ = model.undo()
            return model.previous
        }
        if let item, last.isTrashing, model.isQueued(item.id), model.deck?.current != item.id, let stage = parts.stage.view {
            stage.dropBack(item, by: step)
        } else if let item, model.previous?.id == item.id, let stage = parts.stage.view {
            stage.goBack(by: step)
        } else {
            _ = step()
            Haptics.tick()
        }
        // One card that comes back says enough.
        let out = last.changes.filter { $0.isQueued && !$0.wasQueued }.count
        let back = last.changes.filter { $0.wasQueued && !$0.isQueued }.count
        if out > 1 || (out == 1 && last.place == nil) {
            toast = Toast("\(itemCount(out)) taken out of the trash")
        } else if back > 0 {
            toast = Toast("\(itemCount(back)) back in the trash")
        }
    }

    private func open(_ item: Item) {
        parts.media.pause(true, for: .covered)
        // The trash isn't part of the deck any more, except for an item someone opened on purpose.
        // After "Continue", what was decided before that is left out here as well.
        let ids = model.deck?.ids.filter { !model.isQueued($0) || $0 == item.id } ?? [item.id]
        Viewer.open(ids, at: item.id, model: model, media: parts.media) { last in
            parts.media.pause(false, for: .covered)
            // Carries on from the last item looked at. Paging decides nothing.
            if !model.isQueued(last) { model.jump(to: last) } else if last != item.id { model.moveOn(from: last) }
            // The same card may still be on top, but its video was stopped while it was covered.
            Task { @MainActor in if parts.media.item == nil { play() } }
        }
    }

    // MARK: Pieces

    private func header(_ deck: Deck) -> some View {
        ZStack {
            Button { sheet = .gallery } label: {
                VStack(spacing: 1) {
                    // Among everything, the month says more.
                    JumpTitle(text: deck.scope == .all ? model.item(deck.current)?.info.month.title ?? deck.title : deck.title)
                    Text("\(min(deck.position + 1, deck.ids.count).formatted()) of \(deck.ids.count.formatted())")
                        .font(.subheadline.monospacedDigit())
                        .foregroundColor(.subdued)
                }
                .frame(minHeight: 44)
                .contentShape(Rectangle())
            }
            .disabled(deck.all.isEmpty)
            .accessibilityElement(children: .combine)
            .accessibilityHint("Shows all of them, to go to one")
            .accessibilityIdentifier("deckTitle")
            .padding(.horizontal, 96)
            HStack(spacing: 0) {
                Button { model.closeDeck() } label: {
                    Image(systemName: "xmark").font(.headline).frame(width: 44, height: 44).contentShape(Rectangle())
                }
                .accessibilityLabel("Close")
                .accessibilityIdentifier("closeDeck")
                Spacer()
                ShrinkButton(model: model) { parts.media.pause($0, for: .covered) }
                ChuteButton(model: model) { parts.media.pause($0, for: .covered) }
            }
        }
        .dynamicTypeSize(...DynamicTypeSize.xxLarge)
        .padding(.horizontal, 12)
    }

    private func details(_ item: Item, _ deck: Deck) -> some View {
        let isFavourite = model.isFavourite(item)
        return HStack(spacing: 4) {
            VStack(alignment: .leading, spacing: 5) {
                Text(item.moment).font(.headline).lineLimit(1).minimumScaleFactor(0.6)
                    .dynamicTypeSize(...DynamicTypeSize.xxxLarge)
                    .accessibilityIdentifier("date")
                // Read out one by one, because some of them can be tapped.
                ZStack(alignment: .leading) {
                    // Holds the height while the size is still being read.
                    Pill(text: " ").hidden()
                    FactPills(
                        model: model, item: item, onTrash: { putBack(item) }, onShrink: { sheet = .shrink(item) },
                        onBurst: { burst = item })
                }
                .dynamicTypeSize(...DynamicTypeSize.xLarge)
            }
            Spacer()
            // No gaps between these, since each one is wide enough to hit.
            HStack(spacing: 0) {
                Button { model.setFavourite(!isFavourite, for: [item]) } label: {
                    icon(isFavourite ? "heart.fill" : "heart").foregroundColor(isFavourite ? .pink : .white)
                }
                .accessibilityLabel(isFavourite ? "Remove from favourites" : "Favourite")
                .accessibilityIdentifier("favourite")
                Button { sheet = .albums(item) } label: { icon("rectangle.stack.badge.plus") }
                    .accessibilityLabel("Add to album")
                    .accessibilityIdentifier("addToAlbum")
                Menu { more(item, deck) } label: { icon("ellipsis") }
                    .accessibilityLabel("More")
                    .accessibilityIdentifier("more")
            }
            .dynamicTypeSize(...DynamicTypeSize.xxLarge)
        }
        .padding(.leading, 16)
        .padding(.trailing, 8)
    }

    /// First what belongs to this item, then what belongs to the whole set.
    @ViewBuilder private func more(_ item: Item, _ deck: Deck) -> some View {
        Section {
            Button { Task { await share([item]) } } label: { Label("Share", systemImage: "square.and.arrow.up") }
            Button { sheet = .info(item) } label: { Label("Info", systemImage: "info.circle") }
            if item.info.kind == .video {
                Button { sheet = .shrink(item) } label: {
                    Label("Make Smaller", systemImage: "arrow.down.right.and.arrow.up.left")
                }
            }
            if item.info.kind == .livePhoto {
                Button { sheet = .shrink(item) } label: { Label("Keep Only the Photo", systemImage: "livephoto.slash") }
            }
            if item.info.isBurst {
                Button { burst = item } label: { Label("Choose Frames", systemImage: "square.stack.3d.down.right") }
            }
        }
        Section {
            if deck.isOnlyOpen {
                Button { model.showAll() } label: { Label("Show All \(deck.all.count.formatted()) Again", systemImage: "rectangle.stack") }
            } else if model.resumePoint != nil {
                Button { model.continueOpen() } label: { Label("Continue with What's Left", systemImage: "arrow.right") }
            }
            if deck.scope != .month(item.info.month) {
                Button { sheet = .month(item.info.month) } label: {
                    Label("Show \(item.info.month.title)", systemImage: "calendar")
                }
            }
            Button { model.reverseDeck() } label: { Label("Reverse Order", systemImage: "arrow.up.arrow.down") }
            Toggle(isOn: Binding(get: { model.skipsKept }, set: { model.setSkipsKept($0) })) {
                Label("Skip Kept Items", systemImage: "forward")
            }
        }
        Section {
            Button(role: .destructive) { startOver(deck) } label: { Label("Start Over", systemImage: "arrow.counterclockwise") }
        }
    }

    private func putBack(_ item: Item) {
        let action = model.setQueued(false, for: [item])
        guard !action.changes.isEmpty else { return }
        Haptics.tick()
        toast = Toast("Taken out of the trash") { model.takeBack(action) }
    }

    /// Asks first, because it can forget the work of many evenings.
    private func startOver(_ deck: Deck) {
        let count = model.keptInDeck
        guard count > 0 else {
            _ = model.startOver()
            return
        }
        Task {
            let answer = await Presenter.ask(
                "Start over?", "\(itemCount(count)) you kept in \(deck.title) will count as new again. The trash stays as it is.",
                [("Start Over", .destructive)])
            guard answer != nil, let action = model.startOver() else { return }
            toast = Toast("Started over") { model.takeBack(action) }
        }
    }

    private func icon(_ name: String) -> some View {
        Image(systemName: name).font(.title3).frame(width: 44, height: 44).contentShape(Rectangle())
    }

    /// At the end there is nothing left to decide, only something to take back.
    private func controls(_ deck: Deck, _ current: Item?) -> some View {
        HStack(spacing: 12) {
            if current != nil {
                Control(title: "Keep", id: "keep", icon: "checkmark", color: .kept, decision: .keep, arm: parts.arm) {
                    parts.stage.view?.decide(.keep)
                }
            }
            Control(title: "Undo", id: "undo", icon: "arrow.uturn.backward", color: .white, arm: parts.arm) { undo() }
                // While iOS deletes the chute, nothing in it can come back.
                .disabled(deck.actions.isEmpty || model.isEmptying)
            if current != nil {
                Control(title: "Trash", id: "queue", icon: "trash.fill", color: .queued, decision: .chute, arm: parts.arm) {
                    parts.stage.view?.decide(.chute)
                }
                .accessibilityHint("Nothing is deleted yet")
            }
        }
        .padding(.horizontal, 16)
        .padding(.bottom, 8)
    }

    /// Lights up when letting go of the card would do the same as this button.
    private struct Control: View {
        let title: String
        let id: String
        let icon: String
        let color: Color
        var decision: Decision?
        @ObservedObject var arm: Arm
        let action: () -> Void

        var body: some View {
            let isLit = decision != nil && arm.decision == decision
            Button(action: action) {
                VStack(spacing: 4) {
                    Image(systemName: icon).font(.title3.bold()).foregroundColor(color).frame(height: 26)
                    Text(title).font(.caption.weight(.medium)).lineLimit(1).minimumScaleFactor(0.8)
                }
                .frame(maxWidth: .infinity, minHeight: 62)
                .dynamicTypeSize(...DynamicTypeSize.xLarge)
            }
            .buttonStyle(TileButtonStyle(fill: isLit ? Color(white: 0.3) : .surface))
            .animation(.easeOut(duration: 0.12), value: isLit)
            .accessibilityLabel(title)
            .accessibilityIdentifier(id)
        }
    }

    private func finished(_ deck: Deck) -> some View {
        let trashed = deck.all.filter { model.isQueued($0) }
        let queued = trashed.count
        let kept = model.keptInDeck
        let open = model.openInDeck
        var next: Month?
        /// The month this was only a part of, if the rest of it is still open.
        var rest: Month?
        var title = open == 0 ? "That was everything" : "That was the last one"
        if case .month(let month) = deck.scope {
            next = model.month(after: month)
            title = open == 0 ? "\(month.title) is done" : "The end of \(month.title)"
            if deck.part != .all {
                title = open == 0 ? "That was everything" : "The end of \(deck.title)"
                if !model.isFinished(month) { rest = month }
            }
        }
        return ScrollView {
            VStack(spacing: 16) {
                Image(systemName: open == 0 ? "checkmark.circle.fill" : "circle.dashed").font(.system(size: 64))
                    .foregroundColor(open == 0 ? .kept : .subdued)
                VStack(spacing: 6) {
                    Text(deck.all.isEmpty ? "Nothing to review" : title).font(.title.bold())
                    if kept + queued > 0 {
                        Text("\(kept.formatted()) kept, \(queued.formatted()) in the trash"
                            + (open == 0 ? "" : ", \(open.formatted()) not decided"))
                            .font(.subheadline.monospacedDigit()).foregroundColor(.subdued)
                            .accessibilityIdentifier("finishedSummary")
                    }
                    if queued > 0 { SpaceToFree(items: trashed.compactMap { model.item($0) }) }
                }
                VStack(spacing: 10) {
                    if open > 0 {
                        wideButton("Go to what's left, \(itemCount(open))", fill: .white, text: .black) { model.continueOpen() }
                            .accessibilityIdentifier("finishedOpen")
                    } else if let rest {
                        wideButton("The rest of \(rest.title)", fill: .white, text: .black) { model.resume(rest) }
                            .accessibilityIdentifier("finishedRest")
                    }
                    let isNextFirst = open == 0 && rest == nil
                    if let next {
                        wideButton("Continue with \(next.title)", fill: isNextFirst ? .white : .surface,
                                   text: isNextFirst ? .black : .white) {
                            model.review(.month(next), isReversed: deck.isReversed)
                        }
                    }
                    if queued > 0 {
                        wideButton("Open the trash, \(itemCount(queued))", fill: .surface, text: .white) { sheet = .chute }
                            .accessibilityIdentifier("finishedChute")
                    }
                    let isOnly = next == nil && queued == 0 && isNextFirst
                    wideButton("Done", fill: isOnly ? .white : .surface, text: isOnly ? .black : .white) { model.closeDeck() }
                        .accessibilityIdentifier("finishedClose")
                }
                .padding(.top, 8)
            }
            .multilineTextAlignment(.center)
            .padding(24)
            .frame(maxWidth: .infinity)
        }
        .defaultScrollAnchor(.center)
        .scrollBounceBehavior(.basedOnSize)
    }

    private func wideButton(
        _ title: String, fill: Color, text: Color, action: @escaping () -> Void
    ) -> some View {
        Button(action: action) {
            Text(title).font(.headline.monospacedDigit()).foregroundColor(text).lineLimit(1).minimumScaleFactor(0.7)
                .padding(.horizontal, 12).frame(maxWidth: 320, minHeight: 52)
        }
        .buttonStyle(TileButtonStyle(fill: fill))
    }
}

/// What emptying the trash would bring for these. Appears once it is known.
private struct SpaceToFree: View {
    let items: [Item]
    @State private var bytes: Int64?

    var body: some View {
        Text(bytes.map { "About \(sizeText($0)) to free by emptying the trash" } ?? " ")
            .font(.subheadline.monospacedDigit()).foregroundColor(.subdued)
            .accessibilityIdentifier("finishedSpace")
            .task(id: items.count) {
                let sizes = await SizeIndex.shared.sizes(of: items.map(\.asset))
                if !Task.isCancelled, !sizes.isEmpty { bytes = sizes.values.reduce(0, +) }
            }
    }
}
