import AVFoundation
import Photos
import PhotosUI
import SwiftUI

/// Plays the one video or Live Photo that is on screen, inside a view it is given.
@MainActor
final class MediaController: ObservableObject {
    enum Phase: Equatable { case idle, loading(Double?), inCloud, ready, failed }

    enum PauseReason { case background, covered }

    @Published private(set) var phase = Phase.idle
    @Published private(set) var item: Item?
    @Published private(set) var time = 0.0
    @Published private(set) var isPlaying = false
    @Published private(set) var isSoundOn = false

    private let player = AVPlayer()
    private let videoView = PlayerView()
    private let liveView = PHLivePhotoView()
    private weak var host: UIView?
    private var request: PHImageRequestID?
    private var timeObserver: Any?
    private var endObserver: NSObjectProtocol?
    private var readyObserver: NSKeyValueObservation?
    /// Changes on every start and stop, so that late answers from iOS are ignored.
    private var token = UUID()
    private var pauses: Set<PauseReason> = []
    private var isScrubbing = false
    private var isSeeking = false
    private var pendingSeek: Double?

    /// Never interrupts music, and follows the silent switch.
    nonisolated static func useQuietAudio() {
        try? AVAudioSession.sharedInstance().setCategory(.ambient)
    }

    init() {
        player.isMuted = true
        videoView.playerLayer.player = player
        videoView.playerLayer.videoGravity = .resizeAspect
        videoView.isUserInteractionEnabled = false
        liveView.contentMode = .scaleAspectFit
        liveView.isMuted = true
    }

    /// Waits until the last card is gone before touching players or loading. That keeps the picture on a
    /// video that flies away, and fast swiping doesn't start dozens of clips.
    func show(_ item: Item?, in host: UIView?) {
        reset()
        let current = token
        if let item, host != nil, item.info.kind != .photo {
            self.item = item
            self.host = host
        }
        Task {
            try? await Task.sleep(nanoseconds: 350_000_000)
            guard token == current else { return }
            detach()
            guard let item = self.item else { return }
            if item.info.kind == .video { loadVideo(item, allowDownload: false) } else { loadLive(item) }
        }
    }

    func stop() {
        reset()
        detach()
    }

    /// Forgets the item. Its last frame stays where it is.
    private func reset() {
        token = UUID()
        if let request { PHImageManager.default().cancelImageRequest(request) }
        request = nil
        player.pause()
        if let timeObserver { player.removeTimeObserver(timeObserver) }
        timeObserver = nil
        if let endObserver { NotificationCenter.default.removeObserver(endObserver) }
        endObserver = nil
        readyObserver = nil
        pendingSeek = nil
        isScrubbing = false
        guard item != nil else { return }
        item = nil
        host = nil
        time = 0
        isPlaying = false
        phase = .idle
    }

    private func detach() {
        if player.currentItem != nil { player.replaceCurrentItem(with: nil) }
        videoView.removeFromSuperview()
        guard liveView.livePhoto != nil else { return }
        liveView.stopPlayback()
        liveView.livePhoto = nil
        liveView.removeFromSuperview()
    }

    private func attach(_ view: UIView) {
        guard let host else { return }
        view.frame = host.bounds
        view.autoresizingMask = [.flexibleWidth, .flexibleHeight]
        host.addSubview(view)
    }

    // MARK: Live Photos

    private func loadLive(_ item: Item) {
        guard let host else { return }
        let current = token
        let options = PHLivePhotoRequestOptions()
        options.isNetworkAccessAllowed = true
        let scale = host.traitCollection.displayScale
        let pixels = CGSize(width: host.bounds.width * scale, height: host.bounds.height * scale)
        phase = .loading(nil)
        request = PHImageManager.default().requestLivePhoto(
            for: item.asset, targetSize: pixels, contentMode: .aspectFit, options: options
        ) { [weak self] live, info in
            let isDraft = info?[PHLivePhotoInfoIsDegradedKey] as? Bool ?? false
            DispatchQueue.main.async {
                guard let self, self.token == current, !isDraft else { return }
                guard let live else {
                    self.phase = .failed
                    return
                }
                self.liveView.livePhoto = live
                self.attach(self.liveView)
                self.phase = .ready
                // A short glimpse shows that it moves. Holding a finger on it plays it in full.
                if !UIAccessibility.isReduceMotionEnabled { self.liveView.startPlayback(with: .hint) }
            }
        }
    }

    func playLive() { liveView.startPlayback(with: .full) }

    // MARK: Videos

    func download() {
        if let item { loadVideo(item, allowDownload: true) }
    }

    private func loadVideo(_ item: Item, allowDownload: Bool) {
        let current = token
        phase = .loading(nil)
        let options = PHVideoRequestOptions()
        options.deliveryMode = .automatic
        options.isNetworkAccessAllowed = allowDownload
        options.progressHandler = { [weak self] value, _, _, _ in
            DispatchQueue.main.async {
                guard let self, self.token == current, case .loading = self.phase else { return }
                self.phase = .loading(value)
            }
        }
        request = PHImageManager.default().requestPlayerItem(
            forVideo: item.asset, options: options
        ) { [weak self] playerItem, info in
            let inCloud = info?[PHImageResultIsInCloudKey] as? Bool ?? false
            DispatchQueue.main.async {
                guard let self, self.token == current else { return }
                if let playerItem {
                    self.start(playerItem)
                } else {
                    self.phase = inCloud && !allowDownload ? .inCloud : .failed
                }
            }
        }
    }

    private func start(_ playerItem: AVPlayerItem) {
        let current = token
        player.replaceCurrentItem(with: playerItem)
        endObserver = NotificationCenter.default.addObserver(
            forName: .AVPlayerItemDidPlayToEndTime, object: playerItem, queue: .main
        ) { [weak self] _ in
            DispatchQueue.main.async {
                guard let self, self.token == current else { return }
                self.player.seek(to: .zero)
                self.resumeOrPause()
            }
        }
        timeObserver = player.addPeriodicTimeObserver(
            forInterval: CMTime(value: 1, timescale: 10), queue: .main
        ) { [weak self] now in
            DispatchQueue.main.async {
                guard let self, self.token == current, !self.isScrubbing else { return }
                self.time = now.seconds
            }
        }
        // The still image stays visible until the first frame is there.
        videoView.isHidden = true
        attach(videoView)
        readyObserver = videoView.playerLayer.observe(\.isReadyForDisplay, options: [.initial, .new]) { [weak self] layer, _ in
            guard layer.isReadyForDisplay else { return }
            DispatchQueue.main.async {
                guard let self, self.token == current else { return }
                self.videoView.isHidden = false
            }
        }
        phase = .ready
        isPlaying = true
        resumeOrPause()
    }

    func togglePlaying() {
        guard phase == .ready else { return }
        isPlaying.toggle()
        resumeOrPause()
    }

    func toggleSound() {
        isSoundOn.toggle()
        let session = AVAudioSession.sharedInstance()
        if isSoundOn {
            // Someone who asks for sound gets it, even in silent mode. Music keeps playing.
            try? session.setCategory(.playback, mode: .default, options: .mixWithOthers)
        } else {
            Self.useQuietAudio()
        }
        player.isMuted = !isSoundOn
        liveView.isMuted = !isSoundOn
    }

    /// One seek at a time, always to the newest position. Otherwise they pile up and lag.
    func scrub(to seconds: Double, isEditing: Bool) {
        if isEditing { player.pause() }
        isScrubbing = isEditing
        time = seconds
        pendingSeek = seconds
        seekNext()
        if !isEditing { resumeOrPause() }
    }

    private func seekNext() {
        guard !isSeeking, let target = pendingSeek else { return }
        pendingSeek = nil
        isSeeking = true
        let slack = CMTime(seconds: 0.1, preferredTimescale: 600)
        player.seek(
            to: CMTime(seconds: target, preferredTimescale: 600), toleranceBefore: slack, toleranceAfter: slack
        ) { [weak self] _ in
            DispatchQueue.main.async {
                self?.isSeeking = false
                self?.seekNext()
            }
        }
    }

    /// Plays only while nothing holds it back, whatever order the reasons come and go in.
    func pause(_ isPaused: Bool, for reason: PauseReason) {
        if isPaused { pauses.insert(reason) } else { pauses.remove(reason) }
        resumeOrPause()
    }

    private func resumeOrPause() {
        guard phase == .ready, item?.info.kind == .video else { return }
        if isPlaying, pauses.isEmpty, !isScrubbing { player.play() } else { player.pause() }
    }
}

private final class PlayerView: UIView {
    override class var layerClass: AnyClass { AVPlayerLayer.self }
    var playerLayer: AVPlayerLayer { layer as! AVPlayerLayer }
}

/// Controls for the video or Live Photo on screen. Empty for a plain photo.
struct MediaBar: View {
    @ObservedObject var media: MediaController

    var body: some View {
        if let item = media.item {
            HStack(spacing: 10) {
                if item.info.kind == .video { video(item) } else { live }
            }
            .font(.subheadline.monospacedDigit())
            .foregroundColor(.white)
            .frame(maxWidth: .infinity, minHeight: 44)
        }
    }

    @ViewBuilder private func video(_ item: Item) -> some View {
        switch media.phase {
        case .ready:
            icon(media.isPlaying ? "pause.fill" : "play.fill", label: media.isPlaying ? "Pause" : "Play") {
                media.togglePlaying()
            }
            Text(durationText(media.time))
            Slider(
                value: Binding(get: { min(media.time, length(item)) }, set: { media.scrub(to: $0, isEditing: true) }),
                in: 0...length(item)
            ) { isEditing in
                media.scrub(to: media.time, isEditing: isEditing)
            }
            .tint(.white)
            .accessibilityLabel("Position")
            Text(durationText(item.info.duration)).foregroundColor(.subdued)
            icon(media.isSoundOn ? "speaker.wave.2.fill" : "speaker.slash.fill",
                 label: media.isSoundOn ? "Mute" : "Turn sound on") { media.toggleSound() }
        case .inCloud:
            Button { media.download() } label: {
                Label("Load from iCloud (\(durationText(item.info.duration)))", systemImage: "icloud.and.arrow.down")
                    .frame(minHeight: 44)
            }
        case .failed:
            Text("This video couldn't be loaded").foregroundColor(.subdued)
        case .loading(let progress?):
            ProgressLine(done: progress).frame(width: 120)
            Text("Loading from iCloud").foregroundColor(.subdued)
        case .idle, .loading:
            Label(durationText(item.info.duration), systemImage: "video").foregroundColor(.subdued)
        }
    }

    /// The slider needs a range that isn't empty.
    private func length(_ item: Item) -> Double { max(0.1, item.info.duration) }

    private var live: some View {
        HStack(spacing: 10) {
            Button { media.playLive() } label: {
                Label("Live", systemImage: "livephoto")
                    .padding(.horizontal, 14)
                    .frame(minHeight: 32)
                    .background(Color.white.opacity(0.14), in: Capsule())
                    .frame(minHeight: 44)
            }
            .disabled(media.phase != .ready)
            .accessibilityLabel("Play Live Photo")
            .accessibilityIdentifier("playLive")
            icon(media.isSoundOn ? "speaker.wave.2.fill" : "speaker.slash.fill",
                 label: media.isSoundOn ? "Mute" : "Turn sound on") { media.toggleSound() }
        }
    }

    private func icon(_ name: String, label: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: name).frame(width: 36, height: 44).contentShape(Rectangle())
        }
        .accessibilityLabel(label)
    }
}
