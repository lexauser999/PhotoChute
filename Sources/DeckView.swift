import SwiftUI

/// Reviewing one item at a time.
struct DeckView: View {
    @ObservedObject var model: GalleryModel
    @StateObject private var parts = Parts()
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
        let deck = model.deck ?? Deck(scope: .all, upcoming: [])
        let current = model.item(deck.current)
        // While iOS deletes the chute, nothing in it can come back.
        let previous = model.isEmptying ? nil : model.item(deck.previous)
        VStack(spacing: 12) {
            header(deck)
            ZStack {
                if current == nil, model.deck != nil { finished(deck) }
                CardStage(
                    front: deck.upcoming(5).compactMap { model.item($0) },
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
            if let current {
                MediaBar(media: parts.media).padding(.horizontal, 16)
                details(current)
            }
            controls(deck, current, canGoBack: previous != nil)
        }
        .foregroundColor(.white)
        .background(Color.canvas.ignoresSafeArea())
        .preferredColorScheme(.dark)
        .onChange(of: scenePhase) { parts.media.pause($0 != .active, for: .background) }
        .onDisappear { parts.media.stop() }
    }

    private func open(_ item: Item) {
        parts.media.pause(true, for: .covered)
        Viewer.open([item.id], at: item.id, model: model) { parts.media.pause(false, for: .covered) }
    }

    // MARK: Pieces

    private func header(_ deck: Deck) -> some View {
        VStack(spacing: 8) {
            ZStack {
                VStack(spacing: 1) {
                    Text(deck.scope.title).font(.headline).lineLimit(1)
                    Text("\(deck.left.formatted()) left")
                        .font(.subheadline.monospacedDigit())
                        .foregroundColor(.subdued)
                        .accessibilityIdentifier("left")
                }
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
            ProgressLine(done: deck.total == 0 ? 1 : Double(deck.reviewed.count) / Double(deck.total))
        }
        .padding(.horizontal, 16)
    }

    private func details(_ item: Item) -> some View {
        let isFavourite = model.isFavourite(item)
        return HStack(spacing: 4) {
            VStack(alignment: .leading, spacing: 2) {
                Text(item.day).font(.headline).lineLimit(1).minimumScaleFactor(0.7)
                HStack(spacing: 6) {
                    if let time = item.time { Text(time) }
                    if item.info.isScreenCapture {
                        Text(item.info.kind == .video ? "Screen recording" : "Screenshot")
                    }
                }
                .font(.subheadline).foregroundColor(.subdued)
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
            if deck.reviewed.isEmpty, current != nil {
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
        let kept = deck.reviewed.filter { model.decision(for: $0) == .keep }.count
        let queued = deck.reviewed.filter { model.decision(for: $0) == .chute }.count
        var next: GalleryModel.MonthSummary?
        if case .month(let month) = deck.scope { next = model.month(after: month) }
        return VStack(spacing: 16) {
            Image(systemName: "checkmark.circle.fill").font(.system(size: 64)).foregroundColor(.kept)
            Text(deck.total == 0 ? "Nothing left to review" : "\(deck.scope.title) is done").font(.title.bold())
            if deck.total > 0 {
                Text("\(kept.formatted()) kept, \(queued.formatted()) in the chute").foregroundColor(.subdued)
            }
            VStack(spacing: 10) {
                if let next {
                    wideButton("Continue with \(next.month.title)", fill: .white, text: .black) {
                        model.review(.month(next.month))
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
