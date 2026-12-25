import SwiftUI

/// Everything is portrait, except the full-screen viewer.
final class AppDelegate: NSObject, UIApplicationDelegate {
    private static var allowsLandscape = false

    func application(
        _ application: UIApplication, supportedInterfaceOrientationsFor window: UIWindow?
    ) -> UIInterfaceOrientationMask { Self.allowsLandscape ? .allButUpsideDown : .portrait }

    static func allowLandscape(_ isAllowed: Bool) {
        guard isAllowed != allowsLandscape else { return }
        allowsLandscape = isAllowed
        for scene in UIApplication.shared.connectedScenes.compactMap({ $0 as? UIWindowScene }) {
            for window in scene.windows {
                var controller = window.rootViewController
                while let next = controller {
                    next.setNeedsUpdateOfSupportedInterfaceOrientations()
                    controller = next.presentedViewController
                }
            }
            if !isAllowed { scene.requestGeometryUpdate(.iOS(interfaceOrientations: .portrait)) }
        }
    }
}

@main
struct PhotoChuteApp: App {
    @UIApplicationDelegateAdaptor(AppDelegate.self) private var delegate

    init() {
        #if DEBUG
        // The UI tests start from a clean slate with this.
        if CommandLine.arguments.contains("-resetProgress") {
            try? FileManager.default.removeItem(at: ReviewStore.standard.url)
            UserDefaults.standard.removePersistentDomain(forName: Bundle.main.bundleIdentifier ?? "")
        }
        #endif
        UINavigationBar.appearance().titleTextAttributes = [.font: UIFont.rounded(17, .semibold)]
        MediaController.useQuietAudio()
        ShareExport.purge()
    }

    var body: some Scene {
        WindowGroup { RootView() }
    }
}
