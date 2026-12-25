import SwiftUI

/// Reviewing one item at a time.
struct DeckView: View {
    @ObservedObject var model: GalleryModel
    @StateObject private var parts = Parts()
    @State private var showsGallery = false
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
        // While iOS deletes the chute, nothing in it can come back.
        let previous = model.isEmptying ? nil : model.item(deck.previous)
        VStack(spacing: 12) {
            header(deck)
            if let current { details(current) }
            ZStack {
                if current == nil, model.deck != nil { finished(deck) }
                CardStage(
                    front: model.upcoming(),
                    previous: previous,
                    handle: parts.stage,
                    onDecide: { model.swipe($0, $1) },
                    onBack: { model.goBack() },
                    onTap: open,
                    onTopChange: { card in
                        // Called while views update, so publishing has to wait.
                        Task { @MainActor in parts.media.show(card?.item, in: card?.mediaHost) }
                    }
                )
                .allowsHitTesting(current != nil)
                .accessibilityHidden(current == nil)
            }
            .zIndex(1)
            if current != nil { MediaBar(media: parts.media).padding(.horizontal, 16) }
            controls(deck, current, canGoBack: previous != nil)
        }
        .foregroundColor(.white)
        .background(Color.canvas.ignoresSafeArea())
        .preferredColorScheme(.dark)
        .onChange(of: scenePhase) { parts.media.pause($0 != .active, for: .background) }
        .onDisappear { parts.media.stop() }
        .onChange(of: showsGallery) { parts.media.pause($0, for: .covered) }
        .sheet(isPresented: $showsGallery) {
            JumpSheet(model: model, scope: deck.scope, ids: deck.ids, current: deck.current) { model.jump(to: $0.id) }
        }
    }

    private func open(_ item: Item) {
        parts.media.pause(true, for: .covered)
        Viewer.open(model.deck?.ids ?? [item.id], at: item.id, model: model) { last in
            parts.media.pause(false, for: .covered)
            // Carries on from the last item looked at, unless it was just put in the chute.
            if !model.isQueued(last) { model.jump(to: last) }
        }
    }

    // MARK: Pieces

    private func header(_ deck: Deck) -> some View {
        ZStack {
            Button { showsGallery = true } label: {
                VStack(spacing: 1) {
                    JumpTitle(text: deck.scope.title)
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
            .padding(.horizontal, 80)
            HStack {
                Button { model.closeDeck() } label: {
                    Image(systemName: "xmark").font(.headline).frame(width: 44, height: 44).contentShape(Rectangle())
                }
                .accessibilityLabel("Close")
                .accessibilityIdentifier("closeDeck")
                Spacer()
                ChuteButton(model: model) { parts.media.pause($0, for: .covered) }
            }
        }
        .padding(.horizontal, 16)
    }

    private func details(_ item: Item) -> some View {
        let isFavourite = model.isFavourite(item)
        return HStack(spacing: 4) {
            VStack(alignment: .leading, spacing: 2) {
                Text(item.day).font(.headline).lineLimit(1).minimumScaleFactor(0.7)
                HStack(spacing: 0) {
                    Text([item.time, item.info.isScreenCapture
                        ? (item.info.kind == .video ? "Screen recording" : "Screenshot") : nil]
                        .compactMap { $0 }.joined(separator: "  ·  "))
                    FileSizeText(item: item, before: item.time == nil ? "" : "  ·  ")
                    if model.isQueued(item.id) { Text("  ·  In chute").foregroundColor(.queued) }
                }
                .lineLimit(1)
                .font(.subheadline.monospacedDigit()).foregroundColor(.subdued)
            }
            .accessibilityElement(children: .combine)
            .accessibilityIdentifier("date")
            Spacer()
            Button { model.setFavourite(!isFavourite, for: [item]) } label: {
                Image(systemName: isFavourite ? "heart.fill" : "heart")
                    .foregroundColor(isFavourite ? .pink : .white)
                    .font(.title3).frame(width: 44, height: 44).contentShape(Rectangle())
            }
            .accessibilityLabel(isFavourite ? "Remove from favourites" : "Favourite")
            .accessibilityIdentifier("favourite")
            ShareButton(items: { [item] }) {
                Image(systemName: "square.and.arrow.up")
                    .font(.title3).frame(width: 44, height: 44).contentShape(Rectangle())
            }
        }
        .padding(.horizontal, 16)
    }

    private func controls(_ deck: Deck, _ current: Item?, canGoBack: Bool) -> some View {
        VStack(spacing: 8) {
            if !deck.hasMoved, current != nil {
                Text("Left to keep, up for the chute, right to go back")
                    .font(.footnote).foregroundColor(.subdued)
            }
            HStack(spacing: 12) {
                control("Keep", icon: "checkmark", color: .kept) { parts.stage.view?.decide(.keep) }
                    .disabled(current == nil)
                control("Undo", icon: "arrow.uturn.backward", color: .white) { parts.stage.view?.goBack() }
                    .disabled(!canGoBack)
                control("Delete", icon: "tray.and.arrow.down.fill", color: .queued) { parts.stage.view?.decide(.chute) }
                    .disabled(current == nil)
                    .accessibilityHint("Puts it in the chute")
            }
        }
        .padding(.horizontal, 16)
        .padding(.bottom, 8)
    }

    private func control(
        _ title: String, icon: String, color: Color, action: @escaping () -> Void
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
        .accessibilityIdentifier(title.lowercased())
    }

    private func finished(_ deck: Deck) -> some View {
        let queued = deck.ids.filter { model.isQueued($0) }.count
        var next: Month?
        if case .month(let month) = deck.scope { next = model.month(after: month) }
        return VStack(spacing: 16) {
            Image(systemName: "checkmark.circle.fill").font(.system(size: 64)).foregroundColor(.kept)
            Text(deck.ids.isEmpty ? "Nothing to review" : "End of \(deck.scope.title)").font(.title.bold())
            if queued > 0 {
                Text("\(itemCount(queued)) in the chute").foregroundColor(.subdued)
            }
            VStack(spacing: 10) {
                if let next {
                    wideButton("Continue with \(next.title)", fill: .white, text: .black) {
                        model.review(.month(next))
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
