import SwiftUI

@main
struct PhotoChuteApp: App {
    init() {
        #if DEBUG
        // The UI tests start from a clean slate with this.
        if CommandLine.arguments.contains("-resetProgress") {
            try? FileManager.default.removeItem(at: ReviewStore.standard.url)
            UserDefaults.standard.removePersistentDomain(forName: Bundle.main.bundleIdentifier ?? "")
        }
        #endif
        MediaController.useQuietAudio()
        ShareExport.purge()
    }

    var body: some Scene {
        WindowGroup { RootView() }
    }
}
