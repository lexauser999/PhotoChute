import Photos
import SwiftUI

/// The photo being reviewed, its caption and the three buttons.
struct DeckView: View {
    @ObservedObject var model: GalleryModel
    let showChute: () -> Void
    let showMonths: () -> Void

    /// A reviewed photo that is still animating away. It never blocks the next one.
    private struct Leaving {
        let photo: Photo
        let decision: GalleryModel.Decision
        let start: CGSize
        let token = UUID()
    }

    private enum Role { case top, next, waiting, leaving(Leaving) }

    @Environment(\.scenePhase) private var scenePhase
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @GestureState private var isDragging = false
    @State private var offset = CGSize.zero
    @State private var dragIsHorizontal: Bool?
    @State private var leaving: [Leaving] = []
    @State private var returning: (id: String, decision: GalleryModel.Decision)?
    @State private var zoomed: Photo?

    private let swipeDistance: CGFloat = 110
    private let minimumTravel: CGFloat = 24
    private let exitDuration = 0.35

    var body: some View {
        VStack(spacing: 12) {
            GeometryReader { space in deck(in: space.size) }
                .zIndex(1)
            if let photo = model.pending.first { caption(photo) }
            controls
        }
        .onChange(of: isDragging) { dragging in
            // A drag interrupted by the system never reports its end.
            if !dragging { settle() }
        }
        .onChange(of: scenePhase) { _ in settle() }
        .fullScreenCover(item: $zoomed) { ZoomView(photo: $0) }
    }

    // MARK: Deck

    private func deck(in size: CGSize) -> some View {
        ZStack {
            if model.pending.isEmpty {
                FinishedView(model: model, showChute: showChute, showMonths: showMonths)
                    .transition(.opacity)
            }
            ForEach(cards, id: \.photo.id) { card in
                cardView(card.photo, role: card.role, in: size)
            }
            if !model.pending.isEmpty {
                // Holds the gestures, so departing photos can't catch a touch.
                Color.clear
                    .contentShape(Rectangle())
                    .onTapGesture { zoomed = model.pending.first }
                    .gesture(drag)
                    .accessibilityElement()
                    .accessibilityLabel(model.pending.first.map(describe) ?? "Photo")
                    .accessibilityIdentifier("photo")
                    .accessibilityHint("Opens full screen")
                    .accessibilityAction { zoomed = model.pending.first }
                    .accessibilityAction(named: "Keep") { commit(.keep) }
                    .accessibilityAction(named: "Put in the chute") { commit(.chute) }
                    .accessibilityAction(named: "Undo") { undo() }
                    .zIndex(4)
            }
        }
        .frame(width: size.width, height: size.height)
    }

    /// The photo on screen, the next two so they load early, and any still leaving.
    private var cards: [(photo: Photo, role: Role)] {
        let roles: [Role] = [.top, .next, .waiting]
        let front = zip(model.pending.prefix(3), roles).map { (photo: $0, role: $1) }
        let shown = Set(front.map(\.photo.id))
        return front + leaving.filter { !shown.contains($0.photo.id) }.map { (photo: $0.photo, role: .leaving($0)) }
    }

    private func cardView(_ photo: Photo, role: Role, in size: CGSize) -> some View {
        var place = CGSize.zero
        var scale: CGFloat = 1
        var opacity: Double = 1
        var angle: Double = 0
        var level: Double = 0
        var isTop = false
        switch role {
        case .top:
            isTop = true
            level = 2
            place = offset
            if !reduceMotion {
                angle = max(-8, min(8, offset.width / 25))
                if offset.height < 0 { scale = 1 - 0.08 * progress }
            }
        case .next:
            level = 1
            scale = reduceMotion ? 1 : 0.94 + 0.06 * progress
            opacity = Double(progress)
        case .waiting:
            opacity = 0
        case .leaving(let item):
            level = 3
            opacity = 0
            if reduceMotion {
                place = item.start
            } else {
                place = exit(item.decision, in: size)
                angle = item.decision == .keep ? -8 : 0
                scale = item.decision == .keep ? 1 : 0.08
                opacity = item.decision == .keep ? 1 : 0.4
            }
        }
        return PhotoView(photo: photo)
            .overlay { if isTop { swipeLabel } }
            .padding(.horizontal, 12)
            .scaleEffect(scale)
            .rotationEffect(.degrees(angle), anchor: .bottom)
            .offset(place)
            .opacity(opacity)
            .zIndex(level)
            .transition(entrance(of: photo, in: size))
            .allowsHitTesting(false)
            .accessibilityHidden(true)
    }

    /// Kept photos leave to the left. Queued photos shrink into the chute button, top right.
    private func exit(_ decision: GalleryModel.Decision, in size: CGSize) -> CGSize {
        decision == .keep
            ? CGSize(width: -size.width * 1.4, height: 0)
            : CGSize(width: size.width * 0.38, height: -size.height * 0.5 - 60)
    }

    /// An undone photo comes back from where it went.
    private func entrance(of photo: Photo, in size: CGSize) -> AnyTransition {
        guard let returning, returning.id == photo.id else { return .identity }
        if reduceMotion { return .asymmetric(insertion: .opacity, removal: .identity) }
        let from = AnyTransition.offset(exit(returning.decision, in: size))
        return .asymmetric(
            insertion: returning.decision == .keep ? from : from.combined(with: .scale(scale: 0.08)),
            removal: .identity)
    }

    // MARK: Swipe label

    private var progress: CGFloat {
        min(1, max(-offset.width, -offset.height, 0) / swipeDistance)
    }

    @ViewBuilder private var swipeLabel: some View {
        if offset.width < -20 {
            badge("Keep", icon: "checkmark", color: .kept)
        } else if offset.height < -20 {
            badge("Chute", icon: "tray.and.arrow.down.fill", color: .queued)
        }
    }

    private func badge(_ text: String, icon: String, color: Color) -> some View {
        let isArmed = progress >= 1
        return Label(text, systemImage: icon)
            .font(.title2.bold())
            .foregroundColor(isArmed ? .black : color)
            .padding(.horizontal, 20)
            .padding(.vertical, 12)
            .background(isArmed ? color : .black.opacity(0.7), in: Capsule())
            .overlay { Capsule().strokeBorder(color, lineWidth: 2) }
            .scaleEffect(isArmed && !reduceMotion ? 1.08 : 1)
            .opacity(Double(min(1, progress * 1.6)))
            .animation(.spring(response: 0.25, dampingFraction: 0.6), value: isArmed)
    }

    // MARK: Caption and buttons

    private func caption(_ photo: Photo) -> some View {
        VStack(spacing: 4) {
            HStack(spacing: 8) {
                Text(dateText(photo))
                if photo.asset.isFavorite { Image(systemName: "heart.fill").foregroundColor(.pink) }
                if photo.asset.mediaSubtypes.contains(.photoLive) { Image(systemName: "livephoto") }
                if photo.asset.mediaSubtypes.contains(.photoScreenshot) { Text("Screenshot") }
            }
            .font(.subheadline)
            .foregroundColor(.subdued)
            if !model.hasReviewed {
                Text("Swipe left to keep, up for the chute. Tap to zoom.")
                    .font(.footnote)
            }
        }
        .multilineTextAlignment(.center)
        .padding(.horizontal, 16)
        .accessibilityHidden(model.hasReviewed)
    }

    private func dateText(_ photo: Photo) -> String {
        photo.asset.creationDate?.formatted(date: .long, time: .omitted) ?? "No date"
    }

    private func describe(_ photo: Photo) -> String {
        var parts = [photo.asset.mediaSubtypes.contains(.photoScreenshot) ? "Screenshot" : "Photo", dateText(photo)]
        if photo.asset.isFavorite { parts.append("favourite") }
        return parts.joined(separator: ", ")
    }

    private var controls: some View {
        HStack(spacing: 12) {
            control("Keep", icon: "checkmark", color: .kept) { commit(.keep) }
                .disabled(model.pending.isEmpty)
            control("Undo", icon: "arrow.uturn.backward", color: .white) { undo() }
                .disabled(!model.canUndo)
            control("Delete", icon: "tray.and.arrow.down.fill", color: .queued) { commit(.chute) }
                .disabled(model.pending.isEmpty)
                .accessibilityHint("Puts the photo in the chute")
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
            .frame(maxWidth: .infinity, minHeight: 64)
        }
        .buttonStyle(TileButtonStyle())
        .accessibilityLabel(title)
        .accessibilityIdentifier(title.lowercased())
    }

    // MARK: Swiping

    private var drag: some Gesture {
        DragGesture(minimumDistance: 10)
            .updating($isDragging) { _, state, _ in state = true }
            .onChanged { value in
                if dragIsHorizontal == nil {
                    // The first movement decides the axis for the whole drag.
                    dragIsHorizontal = abs(value.translation.width) > abs(value.translation.height)
                    Haptics.prepare()
                }
                let wasArmed = progress >= 1
                offset = resisted(value.translation)
                if !wasArmed, progress >= 1 { Haptics.tick() }
            }
            .onEnded { value in
                let isHorizontal = dragIsHorizontal
                    ?? (abs(value.translation.width) > abs(value.translation.height))
                let travel = isHorizontal ? value.translation.width : value.translation.height
                let end = isHorizontal ? value.predictedEndTranslation.width : value.predictedEndTranslation.height
                dragIsHorizontal = nil
                if travel < -minimumTravel, end < -swipeDistance {
                    commit(isHorizontal ? .keep : .chute, haptic: progress < 1)
                } else {
                    settle()
                }
            }
    }

    /// Follows the finger left and up. Right and down do nothing, so they barely move.
    private func resisted(_ size: CGSize) -> CGSize {
        if dragIsHorizontal ?? true {
            return CGSize(width: size.width < 0 ? size.width : size.width / 6, height: 0)
        }
        return CGSize(width: 0, height: size.height < 0 ? size.height : size.height / 6)
    }

    private func settle() {
        dragIsHorizontal = nil
        guard offset != .zero else { return }
        withAnimation(.spring(response: 0.35, dampingFraction: 0.8)) { offset = .zero }
    }

    private func commit(_ decision: GalleryModel.Decision, haptic: Bool = true) {
        guard let photo = model.pending.first else { return }
        if decision == .chute, !photo.asset.canPerform(.delete) {
            settle()
            model.alertMessage = "iOS doesn't allow this photo to be deleted."
            return
        }
        if haptic { Haptics.tick() }
        let item = Leaving(photo: photo, decision: decision, start: offset)
        returning = nil
        withAnimation(reduceMotion ? .easeOut(duration: 0.18) : .easeOut(duration: exitDuration)) {
            leaving.append(item)
            model.decide(decision, for: photo)
            offset = .zero
        }
        DispatchQueue.main.asyncAfter(deadline: .now() + exitDuration + 0.05) {
            leaving.removeAll { $0.token == item.token }
        }
    }

    private func undo() {
        withAnimation(.spring(response: 0.4, dampingFraction: 0.85)) {
            guard let undone = model.undo() else { return }
            returning = (undone.photo.id, undone.decision)
            leaving.removeAll { $0.photo.id == undone.photo.id }
            offset = .zero
        }
    }
}

/// Shown when the selected month, or the whole library, has nothing left to review.
struct FinishedView: View {
    @ObservedObject var model: GalleryModel
    let showChute: () -> Void
    let showMonths: () -> Void

    var body: some View {
        let queued = model.queuedInSelection
        VStack(spacing: 16) {
            Image(systemName: model.total == 0 ? "photo.on.rectangle" : "checkmark.circle.fill")
                .font(.system(size: 56))
                .foregroundColor(model.total == 0 ? .subdued : .kept)
            Text(title).font(.title2.bold())
            if model.total > 0 {
                Text("\(photoCount(model.total - queued)) kept, \(queued.formatted()) in the chute")
                    .foregroundColor(.subdued)
            }
            if model.deletedCount > 0 {
                Text("\(photoCount(model.deletedCount)) deleted so far")
                    .font(.footnote).foregroundColor(.subdued)
            }
            VStack(spacing: 10) {
                if let next = model.nextMonth {
                    wideButton("Continue with \(next.title)", fill: .white, text: .black) {
                        withAnimation { model.select(next) }
                    }
                } else if model.selectedMonth != nil {
                    wideButton("See all months", fill: .surface, text: .white, action: showMonths)
                }
                if !model.chute.isEmpty {
                    wideButton("Open the chute", fill: .queued, text: .black, action: showChute)
                }
            }
            .padding(.top, 8)
        }
        .multilineTextAlignment(.center)
        .padding(24)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private var title: String {
        if model.total == 0 { return "No photos to review" }
        return model.selectedMonth.map { "\($0.title) is done" } ?? "Every photo is reviewed"
    }

    private func wideButton(
        _ title: String, fill: Color, text: Color, action: @escaping () -> Void
    ) -> some View {
        Button(action: action) {
            Text(title).font(.headline).foregroundColor(text).frame(maxWidth: 320, minHeight: 50)
        }
        .buttonStyle(TileButtonStyle(fill: fill))
    }
}
