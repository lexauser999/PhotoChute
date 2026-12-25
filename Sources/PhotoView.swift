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

struct PhotoView: View {
    let asset: PHAsset
    @StateObject private var loader = ImageLoader()

    var body: some View {
        ZStack {
            Color.black
            if let image = loader.image {
                Image(uiImage: image).resizable().scaledToFit()
            }
            if loader.failed {
                Text(loader.image == nil
                    ? "This photo couldn't be loaded"
                    : "Preview only. The full photo couldn't be loaded.")
                    .font(.footnote)
                    .padding(8)
                    .background(.black.opacity(0.6))
            } else if !loader.isFinal {
                ProgressView().tint(.white)
            }
        }
        .onAppear {
            let screen = UIScreen.main
            let size = CGSize(width: screen.bounds.width * screen.scale,
                              height: screen.bounds.height * screen.scale)
            loader.load(asset, size: size, contentMode: .aspectFit)
        }
        .onDisappear { loader.cancel() }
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
