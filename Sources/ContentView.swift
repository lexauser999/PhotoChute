import PhotosUI
import SwiftUI

struct ContentView: View {
    @StateObject private var model = GalleryModel()
    @State private var showingChute = false
    @State private var showingMonths = false

    var body: some View {
        VStack(spacing: 12) {
            switch model.phase {
            case .loading:
                ProgressView().tint(.white).frame(maxWidth: .infinity, maxHeight: .infinity)
            case .denied:
                denied
            case .ready:
                header
                DeckView(model: model, showChute: { showingChute = true }, showMonths: { showingMonths = true })
            }
        }
        .foregroundColor(.white)
        .background(Color.canvas.ignoresSafeArea())
        .preferredColorScheme(.dark)
        .task { await model.start() }
        .sheet(isPresented: $showingChute) { ChuteView(model: model) }
        .sheet(isPresented: $showingMonths) { MonthsView(model: model) }
        .messageAlert(showingChute ? .constant(nil) : $model.alertMessage)
    }

    private var header: some View {
        VStack(spacing: 10) {
            HStack(alignment: .center) {
                VStack(alignment: .leading, spacing: 2) {
                    Button { showingMonths = true } label: {
                        HStack(spacing: 6) {
                            Text(model.selectedMonth?.title ?? "All photos").font(.title2.bold()).lineLimit(1)
                            Image(systemName: "chevron.down").font(.footnote.bold()).foregroundColor(.subdued)
                        }
                        .minimumScaleFactor(0.7)
                        .frame(minHeight: 44)
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .accessibilityHint("Choose a month")
                    .accessibilityIdentifier("months")
                    Text("\(model.pending.count.formatted()) left")
                        .font(.subheadline.monospacedDigit())
                        .foregroundColor(.subdued)
                        .contentTransition(.numericText())
                        .accessibilityIdentifier("left")
                }
                Spacer()
                chuteButton
            }
            progress
            if model.isLimited {
                Button("Only the photos you selected. Select more") { selectMorePhotos() }
                    .font(.footnote)
                    .foregroundColor(.subdued)
                    .frame(minHeight: 32)
            }
        }
        .padding(.horizontal, 16)
    }

    private var chuteButton: some View {
        let isEmpty = model.chute.isEmpty
        return Button { showingChute = true } label: {
            HStack(spacing: 6) {
                Image(systemName: isEmpty ? "tray" : "tray.full.fill")
                Text(model.chute.count.formatted())
                    .monospacedDigit()
                    .contentTransition(.numericText())
            }
            .font(.headline)
            .foregroundColor(isEmpty ? .white : .black)
            .padding(.horizontal, 14)
            .frame(minHeight: 44)
        }
        .buttonStyle(TileButtonStyle(fill: isEmpty ? .surface : .queued))
        .accessibilityLabel("Chute, \(photoCount(model.chute.count))")
        .accessibilityIdentifier("chute")
    }

    private var progress: some View {
        let done = model.total == 0 ? 0 : 1 - Double(model.pending.count) / Double(model.total)
        return Capsule()
            .fill(Color.surface)
            .frame(height: 4)
            .overlay {
                GeometryReader { space in
                    Capsule().fill(.white.opacity(0.85)).frame(width: space.size.width * done)
                }
            }
            .accessibilityHidden(true)
    }

    private var denied: some View {
        VStack(spacing: 12) {
            Image(systemName: "photo.on.rectangle.angled").font(.system(size: 44)).foregroundColor(.subdued)
            Text("Photo access is off").font(.title3.bold())
            Text("PhotoChute needs access to show your photos.").foregroundColor(.subdued)
            Button("Open Settings") {
                if let url = URL(string: UIApplication.openSettingsURLString) {
                    UIApplication.shared.open(url)
                }
            }
            .buttonStyle(.borderedProminent)
        }
        .multilineTextAlignment(.center)
        .padding()
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private func selectMorePhotos() {
        let scene = UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first
        guard let root = scene?.keyWindow?.rootViewController else { return }
        PHPhotoLibrary.shared().presentLimitedLibraryPicker(from: root)
    }
}
