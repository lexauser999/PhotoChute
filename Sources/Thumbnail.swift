import Photos
import SwiftUI

/// One shared cache for every small image.
enum Thumbnails {
    static let manager = PHCachingImageManager()
    static let options: PHImageRequestOptions = {
        let options = PHImageRequestOptions()
        options.deliveryMode = .opportunistic
        options.resizeMode = .fast
        options.isNetworkAccessAllowed = true
        return options
    }()
}

@MainActor
private final class ThumbnailLoader: ObservableObject {
    @Published private(set) var image: UIImage?
    private var request: PHImageRequestID?
    private var id: String?

    func load(_ asset: PHAsset, pixels: CGFloat) {
        guard id != asset.localIdentifier else { return }
        clear()
        let wanted = asset.localIdentifier
        id = wanted
        request = Thumbnails.manager.requestImage(
            for: asset, targetSize: CGSize(width: pixels, height: pixels),
            contentMode: .aspectFill, options: Thumbnails.options
        ) { [weak self] image, _ in
            guard let self, self.id == wanted, let image else { return }
            self.image = image
        }
    }

    /// Lazy containers can keep views that scrolled away, so the image has to go.
    func clear() {
        if let request { Thumbnails.manager.cancelImageRequest(request) }
        request = nil
        id = nil
        image = nil
    }
}

/// Fills whatever frame it is given.
struct ThumbnailView: View {
    let asset: PHAsset?
    var pixels: CGFloat = 360
    @StateObject private var loader = ThumbnailLoader()

    var body: some View {
        Color.surface
            .overlay {
                if let image = loader.image {
                    Image(uiImage: image).resizable().scaledToFill()
                }
            }
            .clipped()
            .contentShape(Rectangle())
            .onAppear { if let asset { loader.load(asset, pixels: pixels) } }
            .onChange(of: asset?.localIdentifier) { _ in if let asset { loader.load(asset, pixels: pixels) } }
            .onDisappear { loader.clear() }
            .accessibilityHidden(true)
    }
}
