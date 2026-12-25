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
        .task { await model.start() }
        .onChange(of: scenePhase) { phase in if phase != .active { model.saveNow() } }
        .fullScreenCover(isPresented: Binding(
            get: { model.deck != nil }, set: { if !$0 { model.closeDeck() } }
        )) { DeckView(model: model) }
    }

    private var tabs: some View {
        TabView {
            ReviewView(model: model).tabItem { Label("Review", systemImage: "rectangle.stack") }
            LibraryView(model: model).tabItem { Label("Library", systemImage: "photo.on.rectangle") }
            AlbumsView(model: model).tabItem { Label("Albums", systemImage: "square.grid.2x2") }
            InsightsView(model: model).tabItem { Label("Insights", systemImage: "chart.bar") }
        }
        .tint(.white)
    }

    private var welcome: some View {
        VStack(spacing: 20) {
            Spacer()
            Image(systemName: "tray.and.arrow.down.fill").font(.system(size: 72)).foregroundColor(.queued)
            Text("Clean up your photos,\none swipe at a time").font(.largeTitle.bold())
            Text("Swipe left to keep. Swipe up to queue in the chute. Nothing is deleted until you empty the chute.")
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

/// The chute, one tap away on every screen.
struct ChuteButton: View {
    @ObservedObject var model: GalleryModel
    var onOpenChange: (Bool) -> Void = { _ in }
    @State private var isOpen = false

    var body: some View {
        let isEmpty = model.chute.isEmpty
        Button { isOpen = true } label: {
            HStack(spacing: 6) {
                Image(systemName: isEmpty ? "tray" : "tray.full.fill")
                Text(model.chute.count.formatted()).monospacedDigit()
            }
            .font(.subheadline.weight(.semibold))
            .foregroundColor(isEmpty ? .white : .queued)
            .padding(.horizontal, 6)
            .frame(minHeight: 44)
            .contentShape(Rectangle())
        }
        .accessibilityLabel("Chute, \(itemCount(model.chute.count))")
        .accessibilityIdentifier("chute")
        .onChange(of: isOpen, perform: onOpenChange)
        .sheet(isPresented: $isOpen) { ChuteView(model: model) }
    }
}
