import PhotosUI
import SwiftUI

struct RootView: View {
    @StateObject private var model = GalleryModel()
    @Environment(\.scenePhase) private var scenePhase

    var body: some View {
        Group {
            switch model.phase {
            case .loading: ProgressView().tint(.white)
            case .welcome: welcome
            case .denied: denied
            case .ready: tabs
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .foregroundColor(.white)
        .background(Color.canvas.ignoresSafeArea())
        .preferredColorScheme(.dark)
        .appFont()
        .task { await model.start() }
        .onChange(of: scenePhase) { _, phase in if phase != .active { model.saveNow() } }
        .fullScreenCover(isPresented: Binding(
            get: { model.deck != nil }, set: { if !$0 { model.closeDeck() } }
        )) { DeckView(model: model) }
    }

    private var tabs: some View {
        TabView {
            ReviewView(model: model, feed: model.feed).tabItem { Label("Review", systemImage: "hand.draw.fill") }
            PhotosView(model: model).tabItem { Label("Photos", systemImage: "square.grid.2x2.fill") }
            AlbumsView(model: model, feed: model.feed).tabItem { Label("Albums", systemImage: "rectangle.stack.fill") }
            InsightsView(model: model, feed: model.feed).tabItem { Label("Insights", systemImage: "chart.bar.fill") }
        }
        .tint(.white)
    }

    private var welcome: some View {
        ScrollView {
            VStack(spacing: 28) {
                Image(systemName: "photo.stack.fill").font(.system(size: 64)).foregroundColor(.white)
                    .padding(.top, 48)
                Text("Clean up your photos").font(.largeTitle.bold()).multilineTextAlignment(.center)
                VStack(spacing: 10) {
                    gesture("arrow.left", "Swipe left", "Keep it and see the next one")
                    gesture("arrow.up", "Swipe up", "Move it to the trash")
                    gesture("arrow.right", "Swipe right", "Look back")
                }
                Text("Nothing is deleted until you empty the trash. Your photos never leave your iPhone.")
                    .foregroundColor(.subdued).multilineTextAlignment(.center)
            }
            .padding(24)
            .frame(maxWidth: 500)
            .frame(maxWidth: .infinity)
        }
        .safeAreaInset(edge: .bottom) {
            Button { Task { await model.askForAccess() } } label: {
                Text("Continue").font(.headline).foregroundColor(.black).frame(maxWidth: 452, minHeight: 54)
            }
            .buttonStyle(TileButtonStyle(fill: .white))
            .accessibilityIdentifier("welcomeContinue")
            .padding(24)
        }
    }

    private func gesture(_ icon: String, _ title: String, _ text: String) -> some View {
        HStack(spacing: 16) {
            Image(systemName: icon).font(.title2.bold())
                .foregroundColor(icon == "arrow.up" ? .queued : icon == "arrow.left" ? .kept : .white).frame(width: 40)
            VStack(alignment: .leading, spacing: 2) {
                Text(title).font(.headline)
                Text(text).font(.subheadline).foregroundColor(.subdued)
            }
            Spacer(minLength: 0)
        }
        .padding(16)
        .background(Color.surface, in: RoundedRectangle(cornerRadius: 18, style: .continuous))
        .accessibilityElement(children: .combine)
    }

    private var denied: some View {
        VStack(spacing: 0) {
            EmptyNote(
                icon: "photo.on.rectangle.angled", title: "Photo access is off",
                text: "PhotoChute needs access to show your photos. You can turn it on in Settings.")
            Button {
                if let url = URL(string: UIApplication.openSettingsURLString) { UIApplication.shared.open(url) }
            } label: {
                Text("Open Settings").font(.headline).foregroundColor(.black).frame(maxWidth: .infinity, minHeight: 54)
            }
            .buttonStyle(TileButtonStyle(fill: .white))
        }
        .padding(24)
    }
}

/// What belongs at the top right of every screen.
struct StatusButtons: View {
    let model: GalleryModel

    var body: some View {
        HStack(spacing: 2) {
            ShrinkButton(model: model)
            ChuteButton(model: model)
        }
    }
}

/// The trash, one tap away on every screen. The code calls it the chute, which is what the app is named after.
struct ChuteButton: View {
    @ObservedObject var model: GalleryModel
    var onOpenChange: (Bool) -> Void = { _ in }
    @State private var isOpen = false

    var body: some View {
        let isEmpty = model.chute.isEmpty
        Button { isOpen = true } label: {
            HStack(spacing: 6) {
                Image(systemName: isEmpty ? "trash" : "trash.fill")
                if !isEmpty { Text(model.chute.count.formatted()).monospacedDigit() }
            }
            .font(.subheadline.weight(.semibold))
            .foregroundColor(.white)
            .padding(.horizontal, 6)
            .frame(minWidth: 44, minHeight: 44)
            .contentShape(Rectangle())
        }
        .accessibilityLabel("Trash, \(itemCount(model.chute.count))")
        .accessibilityIdentifier("chute")
        .onChange(of: isOpen) { _, isOpen in onOpenChange(isOpen) }
        .sheet(isPresented: $isOpen) { ChuteView(model: model) }
    }
}
