import SwiftUI

struct ChuteView: View {
    @ObservedObject var model: GalleryModel
    @Environment(\.dismiss) private var dismiss

    private let columns = [GridItem(.adaptive(minimum: 100), spacing: 3)]
    /// iOS can fail to answer a delete request, so waiting must not trap anyone here.
    private var isLocked: Bool { model.isEmptying && !model.isDeleteSlow }

    var body: some View {
        NavigationStack {
            Group {
                if model.chute.isEmpty { empty } else { grid }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .background(Color.canvas.ignoresSafeArea())
            .navigationTitle("Chute")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Close") { dismiss() }.disabled(isLocked)
                }
            }
        }
        .preferredColorScheme(.dark)
        .interactiveDismissDisabled(isLocked)
        .messageAlert($model.alertMessage)
    }

    private var empty: some View {
        VStack(spacing: 12) {
            Image(systemName: model.lastDeleted > 0 ? "checkmark.circle.fill" : "tray")
                .font(.system(size: 52))
                .foregroundColor(model.lastDeleted > 0 ? .kept : .subdued)
            Text("The chute is empty").font(.title3.bold())
            Text(model.lastDeleted > 0
                ? "\(photoCount(model.lastDeleted)) deleted. The space is freed once they leave Recently Deleted in the Photos app, after about 30 days."
                : "Swipe a photo up to queue it here. Nothing is deleted until you empty the chute.")
                .foregroundColor(.subdued)
        }
        .multilineTextAlignment(.center)
        .padding(32)
    }

    private var grid: some View {
        ScrollView {
            Text("Tap a photo to put it back.")
                .font(.footnote)
                .foregroundColor(.subdued)
                .padding(.top, 8)
            LazyVGrid(columns: columns, spacing: 3) {
                ForEach(model.chute) { photo in
                    Button { withAnimation { model.putBack(photo) } } label: {
                        ThumbnailView(asset: photo.asset)
                            .overlay(alignment: .bottomLeading) {
                                if photo.asset.isFavorite {
                                    Image(systemName: "heart.fill").font(.caption)
                                        .foregroundColor(.white).shadow(radius: 2).padding(6)
                                }
                            }
                            .clipShape(RoundedRectangle(cornerRadius: 6, style: .continuous))
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel("Put back photo")
                }
            }
            .padding(.horizontal, 3)
        }
        .disabled(model.isEmptying)
        .safeAreaInset(edge: .bottom) { footer }
    }

    private var footer: some View {
        let favourites = model.chute.filter(\.asset.isFavorite).count
        return VStack(spacing: 10) {
            if model.isDeleteSlow {
                Text("Still waiting for iOS. You can close this and keep reviewing. If nothing happens, reopen PhotoChute; your chute is saved.")
                    .font(.footnote)
            } else if favourites > 0 {
                Label("Includes \(favourites.formatted()) of your favourites", systemImage: "heart.fill")
                    .font(.footnote)
            }
            Button {
                Task { await model.emptyChute() }
            } label: {
                Text(model.isEmptying ? "Waiting for iOS…" : "Delete \(photoCount(model.chute.count))")
                    .font(.headline)
                    .foregroundColor(.white)
                    .frame(maxWidth: .infinity, minHeight: 54)
            }
            .buttonStyle(TileButtonStyle(fill: .deletion))
            .disabled(model.isEmptying)
            .accessibilityIdentifier("emptyChute")
        }
        .multilineTextAlignment(.center)
        .padding(16)
        .background(.bar)
    }
}
