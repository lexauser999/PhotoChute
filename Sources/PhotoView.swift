import Photos
import SwiftUI

@MainActor
final class ImageLoader: ObservableObject {
    @Published private(set) var image: UIImage?
    @Published private(set) var isFinal = false
    @Published private(set) var failed = false
    private var request: PHImageRequestID?

    func load(_ asset: PHAsset, size: CGSize, contentMode: PHImageContentMode) {
        guard request == nil, !isFinal else { return }
        failed = false
        let options = PHImageRequestOptions()
        options.isNetworkAccessAllowed = true
        // Called more than once: a quick preview first, then the full image.
        request = PHImageManager.default().requestImage(
            for: asset, targetSize: size, contentMode: contentMode, options: options
        ) { [weak self] result, info in
            guard let self, info?[PHImageCancelledKey] as? Bool != true else { return }
            if let result { self.image = result }
            if info?[PHImageResultIsDegradedKey] as? Bool != true {
                self.isFinal = result != nil
                self.failed = result == nil
            }
        }
    }

    func cancel() {
        if let request, !isFinal { PHImageManager.default().cancelImageRequest(request) }
        request = nil
    }
}

/// A photo as a rounded card in its own shape.
struct PhotoView: View {
    let photo: Photo
    @StateObject private var loader = ImageLoader()

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: 20, style: .continuous)
        Color.surface
            .overlay {
                if let image = loader.image {
                    Image(uiImage: image).resizable().scaledToFit()
                } else if !loader.failed {
                    ProgressView().tint(.white)
                }
            }
            .overlay(alignment: .bottom) { status }
            .aspectRatio(ratio, contentMode: .fit)
            .clipShape(shape)
            .overlay { shape.strokeBorder(.white.opacity(0.1), lineWidth: 1) }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .onAppear {
                let screen = UIScreen.main
                let size = CGSize(width: screen.bounds.width * screen.scale,
                                  height: screen.bounds.height * screen.scale)
                loader.load(photo.asset, size: size, contentMode: .aspectFit)
            }
            .onDisappear { loader.cancel() }
    }

    private var ratio: CGFloat {
        let size = loader.image?.size
            ?? CGSize(width: photo.asset.pixelWidth, height: photo.asset.pixelHeight)
        return size.width > 0 && size.height > 0 ? size.width / size.height : 1
    }

    @ViewBuilder private var status: some View {
        if loader.failed {
            Text(loader.image == nil
                ? "This photo couldn't be loaded"
                : "Preview only. The full photo couldn't be loaded.")
                .font(.footnote)
                .multilineTextAlignment(.center)
                .padding(10)
                .background(.black.opacity(0.7), in: RoundedRectangle(cornerRadius: 10))
                .padding(12)
        }
    }
}

struct ThumbnailView: View {
    let asset: PHAsset
    @StateObject private var loader = ImageLoader()

    var body: some View {
        Color.gray.opacity(0.3)
            .aspectRatio(1, contentMode: .fit)
            .overlay {
                if let image = loader.image {
                    Image(uiImage: image).resizable().scaledToFill()
                }
            }
            .clipped()
            .contentShape(Rectangle())
            .onAppear {
                loader.load(asset, size: CGSize(width: 360, height: 360), contentMode: .aspectFill)
            }
            .onDisappear { loader.cancel() }
    }
}
