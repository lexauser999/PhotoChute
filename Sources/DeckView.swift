import SwiftUI

/// Reviewing one item at a time.
struct DeckView: View {
    @ObservedObject var model: GalleryModel
    @StateObject private var parts = Parts()
    @State private var showsGallery = false
    @State private var toast: String?
    @State private var infoItem: Item?
    @State private var shrinkItem: Item?
    @Environment(\.scenePhase) private var scenePhase

    /// Created once and kept. Not observed here, so playback never redraws the deck.
    private final class Parts: ObservableObject {
        let media: MediaController
        let stage: StageHandle
        @MainActor init() {
            media = MediaController()
            stage = StageHandle()
        }
    }

    var body: some View {
        // Stays filled in while the cover slides away.
        let deck = model.deck ?? Deck(scope: .all, ids: [], isQueued: { _ in false })
        let current = model.item(deck.current)
        VStack(spacing: 12) {
            header(deck, current)
            // Everything around the card keeps its height. If the card changed size with every photo,
            // it would jump while the next one slides in.
            if let shown = current ?? model.item(deck.previous) {
                details(shown).opacity(current == nil ? 0 : 1).accessibilityHidden(current == nil)
            }
            ZStack {
                if current == nil, model.deck != nil { finished(deck) }
                CardStage(
                    front: model.upcoming(),
                    previous: model.item(deck.previous),
                    handle: parts.stage,
                    onDecide: decide,
                    onBack: { model.goBack() },
                    onUndo: undo,
                    onTap: open,
                    onTopChange: { card in
                        // Called while views update, so publishing has to wait.
                        Task { @MainActor in parts.media.show(card?.item, in: card?.mediaHost) }
                    }
                )
                .allowsHitTesting(current != nil)
                .accessibilityHidden(current == nil)
                VStack {
                    Spacer()
                    if let toast {
                        Text(toast).font(.subheadline.weight(.semibold)).foregroundColor(.white)
                            .padding(.horizontal, 16).frame(minHeight: 40)
                            .background(.black.opacity(0.8), in: Capsule())
                            .accessibilityIdentifier("toast")
                    } else if !deck.hasMoved, current != nil, let resume = model.resumePoint {
                        Button { model.jump(to: resume.id) } label: {
                            Label("Continue at \(resume.number.formatted()) of \(deck.ids.count.formatted())", systemImage: "arrow.right")
                                .font(.headline.monospacedDigit()).foregroundColor(.canvas)
                                .padding(.horizontal, 20).frame(minHeight: 48)
                        }
                        .buttonStyle(TileButtonStyle(fill: .white, radius: 24))
                        .shadow(color: .black.opacity(0.4), radius: 10, y: 3)
                        .accessibilityIdentifier("resume")
                    }
                }
                .padding(.bottom, 16)
            }
            .zIndex(1)
            ZStack {
                Color.clear
                if let current {
                    MediaBar(media: parts.media)
                    if !deck.hasMoved, current.info.kind == .photo {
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
        .onChange(of: scenePhase) { parts.media.pause($0 != .active, for: .background) }
        .onDisappear { parts.media.stop() }
        .appFont()
        .sheet(item: $infoItem) { InfoView(item: $0) }
        .sheet(item: $shrinkItem) { ShrinkView(item: $0, model: model) }
        .onChange(of: shrinkItem != nil) { parts.media.pause($0, for: .covered) }
        .onChange(of: showsGallery) { parts.media.pause($0, for: .covered) }
        .sheet(isPresented: $showsGallery) {
            JumpSheet(model: model, scope: deck.scope, isDeck: true, current: deck.current) { model.jump(to: $0.id) }
        }
    }

    private func decide(_ decision: Decision, _ item: Item) -> Bool {
        let wasQueued = model.isQueued(item.id)
        guard model.swipe(decision, item) else { return false }
        if wasQueued, decision == .keep { show("Taken out of the trash") }
        return true
    }

    /// The card slides back in if it is the one that left last. Otherwise the deck just goes there.
    private func undo() {
        guard let last = model.deck?.actions.last else { return }
        let wasQueued = model.isQueued(last.id)
        if model.deck?.previous == last.id, let stage = parts.stage.view {
            stage.goBack { model.undo() }
        } else {
            _ = model.undo()
            Haptics.tick()
        }
        if model.isQueued(last.id) != wasQueued {
            show(wasQueued ? "Taken out of the trash" : "Back in the trash")
        }
    }

    private func show(_ text: String) {
        withAnimation(.easeOut(duration: 0.2)) { toast = text }
        UIAccessibility.post(notification: .announcement, argument: text)
        Task {
            try? await Task.sleep(nanoseconds: 1_800_000_000)
            if toast == text { withAnimation { toast = nil } }
        }
    }

    private func open(_ item: Item) {
        parts.media.pause(true, for: .covered)
        Viewer.open(model.deck?.ids ?? [item.id], at: item.id, model: model) { last in
            parts.media.pause(false, for: .covered)
            // Carries on from the last item looked at, unless it was just put in the trash.
            if !model.isQueued(last) { model.jump(to: last) }
        }
    }

    // MARK: Pieces

    private func header(_ deck: Deck, _ current: Item?) -> some View {
        ZStack {
            Button { showsGallery = true } label: {
                VStack(spacing: 1) {
                    // In the whole library, the month says more than "All items".
                    JumpTitle(text: deck.scope == .all ? current?.info.month.title ?? deck.scope.title : deck.scope.title)
                    Text("\(min(deck.position + 1, deck.ids.count).formatted()) of \(deck.ids.count.formatted())")
                        .font(.subheadline.monospacedDigit())
                        .foregroundColor(.subdued)
                }
                .frame(minHeight: 44)
                .contentShape(Rectangle())
            }
            .disabled(deck.ids.isEmpty)
            .accessibilityElement(children: .combine)
            .accessibilityHint("Shows all of them, to go to one")
            .accessibilityIdentifier("deckTitle")
            .padding(.horizontal, 92)
            HStack {
                Button { model.closeDeck() } label: {
                    Image(systemName: "xmark").font(.headline).frame(width: 44, height: 44).contentShape(Rectangle())
                }
                .accessibilityLabel("Close")
                .accessibilityIdentifier("closeDeck")
                ShrinkButton(model: model)
                Spacer()
                ChuteButton(model: model) { parts.media.pause($0, for: .covered) }
            }
        }
        .padding(.horizontal, 16)
    }

    private func details(_ item: Item) -> some View {
        let isFavourite = model.isFavourite(item)
        return HStack(spacing: 4) {
            VStack(alignment: .leading, spacing: 5) {
                Text(item.moment).font(.headline).lineLimit(1).minimumScaleFactor(0.7)
                    .dynamicTypeSize(...DynamicTypeSize.accessibility1)
                ZStack(alignment: .leading) {
                    // Holds the height while the size is still being read.
                    Pill(text: " ").hidden()
                    FactPills(model: model, item: item)
                }
                .dynamicTypeSize(...DynamicTypeSize.accessibility1)
            }
            .accessibilityElement(children: .combine)
            .accessibilityIdentifier("date")
            Spacer()
            // No gaps between these, since each one is wide enough to hit.
            HStack(spacing: 0) {
                Button { model.setFavourite(!isFavourite, for: [item]) } label: {
                    icon(isFavourite ? "heart.fill" : "heart").foregroundColor(isFavourite ? .pink : .white)
                }
                .accessibilityLabel(isFavourite ? "Remove from favourites" : "Favourite")
                .accessibilityIdentifier("favourite")
                ShareButton(items: { [item] }) { icon("square.and.arrow.up") }
                Menu {
                    Button { infoItem = item } label: { Label("Info", systemImage: "info.circle") }
                    if item.info.kind == .video {
                        Button { shrinkItem = item } label: {
                            Label("Make Smaller", systemImage: "arrow.down.right.and.arrow.up.left")
                        }
                    }
                } label: { icon("ellipsis") }
                    .accessibilityLabel("More")
                    .accessibilityIdentifier("more")
            }
        }
        .padding(.leading, 16)
        .padding(.trailing, 8)
    }

    private func icon(_ name: String) -> some View {
        Image(systemName: name).font(.title3).frame(width: 42, height: 44).contentShape(Rectangle())
    }

    private func controls(_ deck: Deck, _ current: Item?) -> some View {
        HStack(spacing: 12) {
            control("Keep", icon: "checkmark", color: .kept) { parts.stage.view?.decide(.keep) }
                .disabled(current == nil)
            control("Undo", icon: "arrow.uturn.backward", color: .white) { undo() }
                // While iOS deletes the chute, nothing in it can come back.
                .disabled(deck.actions.isEmpty || model.isEmptying)
            control("Trash", id: "queue", icon: "trash.fill", color: .queued) { parts.stage.view?.decide(.chute) }
                .disabled(current == nil)
                .accessibilityHint("Nothing is deleted yet")
        }
        .padding(.horizontal, 16)
        .padding(.bottom, 8)
    }

    private func control(
        _ title: String, id: String? = nil, icon: String, color: Color, action: @escaping () -> Void
    ) -> some View {
        Button(action: action) {
            VStack(spacing: 4) {
                Image(systemName: icon).font(.title3.bold()).foregroundColor(color).frame(height: 26)
                Text(title).font(.caption.weight(.medium)).lineLimit(1).minimumScaleFactor(0.6)
            }
            .frame(maxWidth: .infinity, minHeight: 62)
        }
        .buttonStyle(TileButtonStyle())
        .accessibilityLabel(title)
        .accessibilityIdentifier(id ?? title.lowercased())
    }

    private func finished(_ deck: Deck) -> some View {
        let queued = deck.ids.filter { model.isQueued($0) }.count
        var next: Month?
        if case .month(let month) = deck.scope { next = model.month(after: month) }
        return VStack(spacing: 16) {
            Image(systemName: "checkmark.circle.fill").font(.system(size: 64)).foregroundColor(.kept)
            Text(deck.ids.isEmpty ? "Nothing to review" : "End of \(deck.scope.title)").font(.title.bold())
            if queued > 0 {
                Text("\(itemCount(queued)) in the trash").foregroundColor(.subdued)
            }
            VStack(spacing: 10) {
                if let next {
                    wideButton("Continue with \(next.title)", fill: .white, text: .black) {
                        model.review(.month(next), isReversed: deck.isReversed)
                    }
                }
                wideButton("Back to overview", fill: .surface, text: .white) { model.closeDeck() }
            }
            .padding(.top, 8)
        }
        .multilineTextAlignment(.center)
        .padding(24)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private func wideButton(
        _ title: String, fill: Color, text: Color, action: @escaping () -> Void
    ) -> some View {
        Button(action: action) {
            Text(title).font(.headline).foregroundColor(text).frame(maxWidth: 320, minHeight: 52)
        }
        .buttonStyle(TileButtonStyle(fill: fill))
    }
}
