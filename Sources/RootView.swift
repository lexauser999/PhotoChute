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
        .onChange(of: scenePhase) { phase in if phase != .active { model.saveNow() } }
        .fullScreenCover(isPresented: Binding(
            get: { model.deck != nil }, set: { if !$0 { model.closeDeck() } }
        )) { DeckView(model: model) }
    }

    private var tabs: some View {
        TabView {
            ReviewView(model: model, feed: model.feed).tabItem { Label("Review", systemImage: "rectangle.stack.fill") }
            PhotosView(model: model).tabItem { Label("Photos", systemImage: "square.grid.2x2.fill") }
            AlbumsView(model: model, feed: model.feed).tabItem { Label("Albums", systemImage: "square.stack.fill") }
            InsightsView(model: model, feed: model.feed).tabItem { Label("Insights", systemImage: "chart.bar.fill") }
        }
        .tint(.white)
    }

    private var welcome: some View {
        VStack(spacing: 20) {
            Spacer()
            Image(systemName: "photo.stack.fill").font(.system(size: 72)).foregroundColor(.white)
            Text("Clean up your photos,\none swipe at a time").font(.largeTitle.bold())
            Text("Swipe left to keep. Swipe up for the trash. Nothing is deleted until you empty the trash.")
                .foregroundColor(.subdued)
            Spacer()
            Button { Task { await model.askForAccess() } } label: {
                Text("Continue").font(.headline).foregroundColor(.black).frame(maxWidth: .infinity, minHeight: 54)
            }
            .buttonStyle(TileButtonStyle(fill: .white))
            .accessibilityIdentifier("welcomeContinue")
        }
        .multilineTextAlignment(.center)
        .padding(24)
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
                Text(model.chute.count.formatted()).monospacedDigit()
            }
            .font(.subheadline.weight(.semibold))
            .foregroundColor(.white)
            .padding(.horizontal, 6)
            .frame(minHeight: 44)
            .contentShape(Rectangle())
        }
        .accessibilityLabel("Trash, \(itemCount(model.chute.count))")
        .accessibilityIdentifier("chute")
        .onChange(of: isOpen, perform: onOpenChange)
        .sheet(isPresented: $isOpen) { ChuteView(model: model) }
    }
}
