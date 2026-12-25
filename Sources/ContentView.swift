import Photos
import SwiftUI

/// Minimal version: ask for access, then show the newest photo.
struct ContentView: View {
    @State private var image: UIImage?
    @State private var message = "Loading…"

    var body: some View {
        ZStack {
            Color.black.ignoresSafeArea()
            if let image {
                Image(uiImage: image).resizable().scaledToFit()
            } else {
                Text(message).foregroundColor(.white)
            }
        }
        .task { await load() }
    }

    private func load() async {
        let status = await PHPhotoLibrary.requestAuthorization(for: .readWrite)
        guard status == .authorized || status == .limited else {
            message = "Photo access is off. Turn it on in Settings."
            return
        }
        let options = PHFetchOptions()
        options.sortDescriptors = [NSSortDescriptor(key: "creationDate", ascending: false)]
        guard let asset = PHAsset.fetchAssets(with: .image, options: options).firstObject else {
            message = "No photos found."
            return
        }
        let request = PHImageRequestOptions()
        request.isNetworkAccessAllowed = true
        PHImageManager.default().requestImage(
            for: asset,
            targetSize: CGSize(width: 1200, height: 2400),
            contentMode: .aspectFit,
            options: request
        ) { result, _ in
            if let result { image = result }
        }
    }
}
