import Photos
import SwiftUI

struct ContentView: View {
    @StateObject private var model = GalleryModel()
    @Environment(\.scenePhase) private var scenePhase
    @State private var offset = CGSize.zero
    @State private var isCommitting = false
    @State private var showingChute = false

    private let swipeDistance: CGFloat = 110

    var body: some View {
        VStack(spacing: 12) {
            switch model.phase {
            case .loading:
                ProgressView().tint(.white).frame(maxWidth: .infinity, maxHeight: .infinity)
            case .denied:
                denied
            case .ready:
                header
                if model.pending.isEmpty { finished } else { deck }
                controls
            }
        }
        .foregroundColor(.white)
        .background(Color.black.ignoresSafeArea())
        .preferredColorScheme(.dark)
        .task { await model.start() }
        .onChange(of: scenePhase) { _ in
            // A drag interrupted by the system never reports its end.
            if !isCommitting { offset = .zero }
        }
        .sheet(isPresented: $showingChute) { ChuteView(model: model) }
        .messageAlert(showingChute ? .constant(nil) : $model.alertMessage)
    }

    // MARK: Pieces

    private var header: some View {
        HStack {
            VStack(alignment: .leading) {
                Text("\(model.pending.count) left")
                    .font(.headline)
                    .accessibilityIdentifier("left")
                if model.isLimited {
                    Text("Only the photos you selected").font(.caption).foregroundColor(.gray)
                }
            }
            Spacer()
            Button { showingChute = true } label: {
                Label("Chute \(model.chute.count)", systemImage: "tray.and.arrow.down")
            }
            .buttonStyle(.bordered)
            .disabled(isCommitting)
            .accessibilityIdentifier("chute")
        }
        .padding(.horizontal)
    }

    private var deck: some View {
        // The next two photos sit underneath, so they are loaded before they are needed.
        let cards = Array(model.pending.prefix(3))
        return ZStack {
            ForEach(cards, id: \.localIdentifier) { asset in
                let isTop = asset.localIdentifier == cards.first?.localIdentifier
                PhotoView(asset: asset)
                    .overlay { if isTop { swipeLabel } }
                    .offset(isTop ? offset : .zero)
                    .zIndex(isTop ? 1 : 0)
                    .opacity(isTop || asset.localIdentifier == cards.dropFirst().first?.localIdentifier ? 1 : 0)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .clipped()
        .contentShape(Rectangle())
        .gesture(drag)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("Photo")
        .accessibilityIdentifier("photo")
    }

    @ViewBuilder private var swipeLabel: some View {
        if offset.width < -20 {
            badge("KEEP", color: .green, progress: -offset.width / swipeDistance)
        } else if offset.height < -20 {
            badge("CHUTE", color: .red, progress: -offset.height / swipeDistance)
        }
    }

    private func badge(_ text: String, color: Color, progress: CGFloat) -> some View {
        Text(text)
            .font(.largeTitle.bold())
            .padding(12)
            .background(color, in: RoundedRectangle(cornerRadius: 12))
            .opacity(Double(min(progress, 1)))
    }

    private var controls: some View {
        HStack {
            control("Keep", icon: "checkmark", color: .green) { commit(.keep) }
                .disabled(model.pending.isEmpty || isCommitting)
            control("Undo", icon: "arrow.uturn.backward", color: .gray) { model.undo() }
                .disabled(!model.canUndo || isCommitting)
            control("Delete", icon: "trash", color: .red) { commit(.chute) }
                .disabled(model.pending.isEmpty || isCommitting)
        }
        .padding(.bottom, 8)
    }

    private func control(
        _ title: String, icon: String, color: Color, action: @escaping () -> Void
    ) -> some View {
        Button(action: action) {
            VStack(spacing: 6) {
                Image(systemName: icon).font(.title2.bold()).frame(height: 28)
                Text(title).font(.caption)
            }
            .frame(maxWidth: .infinity)
            .padding(.vertical, 8)
            .contentShape(Rectangle())
        }
        .tint(color)
        .accessibilityLabel(title)
        .accessibilityIdentifier(title.lowercased())
    }

    private var finished: some View {
        VStack(spacing: 8) {
            Text("No photos left to review").font(.title3.bold())
            if !model.chute.isEmpty {
                Text("Open the chute to delete the photos you queued.").foregroundColor(.gray)
            }
        }
        .multilineTextAlignment(.center)
        .padding()
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private var denied: some View {
        VStack(spacing: 12) {
            Text("Photo access is off").font(.title3.bold())
            Text("PhotoChute needs access to show your photos.").foregroundColor(.gray)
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

    // MARK: Swiping

    private var drag: some Gesture {
        DragGesture()
            .onChanged { value in
                guard !isCommitting else { return }
                offset = resisted(value.translation)
            }
            .onEnded { value in
                guard !isCommitting else { return }
                let end = value.predictedEndTranslation
                if isHorizontal(value.translation) {
                    if value.translation.width < 0, end.width < -swipeDistance { return commit(.keep) }
                } else {
                    if value.translation.height < 0, end.height < -swipeDistance { return commit(.chute) }
                }
                withAnimation(.spring()) { offset = .zero }
            }
    }

    private func isHorizontal(_ size: CGSize) -> Bool { abs(size.width) > abs(size.height) }

    /// Follows the finger left and up. Right and down do nothing, so they barely move.
    private func resisted(_ size: CGSize) -> CGSize {
        if isHorizontal(size) {
            return CGSize(width: size.width < 0 ? size.width : size.width / 6, height: 0)
        }
        return CGSize(width: 0, height: size.height < 0 ? size.height : size.height / 6)
    }

    private func commit(_ decision: GalleryModel.Decision) {
        guard !isCommitting, let asset = model.pending.first else { return }
        if decision == .chute, !asset.canPerform(.delete) {
            withAnimation(.spring()) { offset = .zero }
            model.alertMessage = "iOS doesn't allow this photo to be deleted."
            return
        }
        isCommitting = true
        let duration = 0.18
        withAnimation(.easeIn(duration: duration)) {
            offset = decision == .keep ? CGSize(width: -600, height: 0) : CGSize(width: 0, height: -1100)
        }
        DispatchQueue.main.asyncAfter(deadline: .now() + duration) {
            model.decide(decision, for: asset)
            offset = .zero
            isCommitting = false
        }
    }
}

extension View {
    func messageAlert(_ message: Binding<String?>) -> some View {
        alert(
            message.wrappedValue ?? "",
            isPresented: Binding(
                get: { message.wrappedValue != nil },
                set: { if !$0 { message.wrappedValue = nil } }
            )
        ) {
            Button("OK", role: .cancel) {}
        }
    }
}
