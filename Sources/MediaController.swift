import AVFoundation
import Network
import Photos
import PhotosUI
import SwiftUI

/// A player with its picture. There are two: one on screen, and one that gets the next video ready.
@MainActor
private final class Stage {
    enum State { case empty, loading(Double?), ready, inCloud, failed }

    let player = AVPlayer()
    let view = PlayerView()
    private(set) var id: String?
    private(set) var state = State.empty { didSet { onChange?() } }
    var onChange: (() -> Void)?
    /// Getting ready didn't work out, for instance because mobile data was spared.
    var needsLoading: Bool {
        switch state {
        case .empty, .inCloud, .failed: return true
        case .loading, .ready: return false
        }
    }
    private var request: PHImageRequestID?
    /// Only the latest request counts.
    private var attempt = 0
    private var watch: Task<Void, Never>?
    /// Only the full quality, for comparing.
    private(set) var isBest = false

    init() {
        player.isMuted = true
        view.playerLayer.player = player
        view.playerLayer.videoGravity = .resizeAspect
        view.isUserInteractionEnabled = false
    }

    /// Also from iCloud, where it starts to play before all of it has arrived.
    func load(_ item: Item, allowDownload: Bool, isBest: Bool = false) {
        clear()
        self.isBest = isBest
        id = item.id
        state = .loading(nil)
        ask(item, allowDownload: allowDownload)
        // iOS sometimes never answers. Asking once more helps then.
        let first = attempt
        watch = Task { [weak self] in
            try? await Task.sleep(nanoseconds: 12_000_000_000)
            guard !Task.isCancelled, let self, self.attempt == first, case .loading(.none) = self.state else { return }
            self.ask(item, allowDownload: allowDownload)
            let second = self.attempt
            try? await Task.sleep(nanoseconds: 20_000_000_000)
            // Then there is a button to try again.
            guard !Task.isCancelled, self.attempt == second, case .loading(.none) = self.state else { return }
            self.attempt += 1
            self.state = .failed
        }
    }

    private func ask(_ item: Item, allowDownload: Bool) {
        attempt += 1
        let attempt = attempt
        if let request { PHImageManager.default().cancelImageRequest(request) }
        let options = PHVideoRequestOptions()
        options.deliveryMode = isBest ? .highQualityFormat : .automatic
        options.isNetworkAccessAllowed = allowDownload
        options.progressHandler = { [weak self] value, _, _, _ in
            DispatchQueue.main.async {
                guard let self, self.attempt == attempt, case .loading = self.state else { return }
                self.state = .loading(value)
            }
        }
        request = PHImageManager.default().requestPlayerItem(
            forVideo: item.asset, options: options
        ) { [weak self] playerItem, info in
            let isInCloud = info?[PHImageResultIsInCloudKey] as? Bool == true
            DispatchQueue.main.async {
                guard let self, self.attempt == attempt, case .loading = self.state else { return }
                if let playerItem {
                    self.player.replaceCurrentItem(with: playerItem)
                    self.state = .ready
                } else {
                    self.state = isInCloud && !allowDownload ? .inCloud : .failed
                }
            }
        }
    }

    func clear() {
        if let request { PHImageManager.default().cancelImageRequest(request) }
        request = nil
        attempt += 1
        watch?.cancel()
        watch = nil
        id = nil
        player.pause()
        if player.currentItem != nil { player.replaceCurrentItem(with: nil) }
        view.removeFromSuperview()
        state = .empty
    }
}

/// Whether loading costs money, or whether someone asked to use little data.
private final class Connection: @unchecked Sendable {
    static let shared = Connection()
    private let monitor = NWPathMonitor()
    var isMetered: Bool { monitor.currentPath.isExpensive || isLow }
    var isLow: Bool { monitor.currentPath.isConstrained }
    private init() { monitor.start(queue: DispatchQueue(label: "connection", qos: .utility)) }
}

/// Plays the one video or Live Photo that is on screen, inside a view it is given.
@MainActor
final class MediaController: ObservableObject {
    /// `inCloud` waits for a tap, because Low Data Mode is on.
    enum Phase: Equatable { case idle, loading(Double?), ready, inCloud, failed }

    enum PauseReason { case background, covered }

    @Published private(set) var phase = Phase.idle
    @Published private(set) var item: Item?
    @Published private(set) var time = 0.0
    @Published private(set) var isPlaying = false
    @Published private(set) var isSoundOn = false
    /// To compare two videos, iOS must not show a lighter version of one of them.
    var needsBest = false
    /// While a card moves, starting a video has to wait.
    var isBusy: () -> Bool = { false }

    private var active = Stage()
    private var waiting = Stage()
    private let liveView = PHLivePhotoView()
    private weak var host: UIView?
    private var liveRequest: PHImageRequestID?
    private var isLiveArriving = false
    private var timeObserver: Any?
    private var endObserver: NSObjectProtocol?
    private var readyObserver: NSKeyValueObservation?
    /// Changes on every start and stop, so that late answers from iOS are ignored.
    private var token = UUID()
    private var pauses: Set<PauseReason> = []
    private var isScrubbing = false
    private var isSeeking = false
    private var pendingSeek: Double?
    /// Where one video goes on, after it was seen in another view.
    private var resume: (id: String, seconds: Double, isPlaying: Bool)?

    /// Never interrupts music, and follows the silent switch.
    nonisolated static func useQuietAudio() {
        try? AVAudioSession.sharedInstance().setCategory(.ambient)
    }

    init() {
        liveView.contentMode = .scaleAspectFit
        liveView.isMuted = true
        _ = Connection.shared
    }

    /// The short wait keeps players and requests out of the first moments of a movement, and means that
    /// fast swiping doesn't start dozens of clips. A card that flies away keeps its last picture.
    func show(_ item: Item?, in host: UIView?, next: Item? = nil) {
        reset()
        let current = token
        if let item, host != nil, item.info.kind != .photo {
            self.item = item
            self.host = host
        }
        Task {
            try? await Task.sleep(nanoseconds: 120_000_000)
            while isBusy(), token == current { try? await Task.sleep(nanoseconds: 40_000_000) }
            guard token == current else { return }
            detachLive()
            if let item = self.item {
                if item.info.kind == .video {
                    // The picture that is leaving belongs to the other one from now on.
                    if waiting.id != item.id || waiting.needsLoading {
                        waiting.load(item, allowDownload: !Connection.shared.isLow, isBest: needsBest)
                    }
                    swap(&active, &waiting)
                    follow()
                } else {
                    loadLive(item)
                }
            }
            // By now the last card is gone for good, so its player can be used again.
            try? await Task.sleep(nanoseconds: 300_000_000)
            while isBusy(), token == current { try? await Task.sleep(nanoseconds: 40_000_000) }
            guard token == current else { return }
            if self.item?.info.kind != .video { active.clear() }
            if let next, next.info.kind == .video {
                if waiting.id != next.id { waiting.load(next, allowDownload: !Connection.shared.isMetered, isBest: needsBest) }
            } else {
                waiting.clear()
            }
        }
    }

    /// Leaves no sound behind, and the silent switch counts again.
    func close() {
        stop()
        setSound(false)
    }

    /// Goes on with what another one was playing: the same place in the video, and the same sound.
    func carryOn(from other: MediaController) {
        setSound(other.isSoundOn)
        guard let item = other.item, item.info.kind == .video, other.phase == .ready else { return }
        if self.item?.id == item.id, phase == .ready {
            isPlaying = other.isPlaying
            scrub(to: other.time, isEditing: false)
        } else {
            resume = (item.id, other.time, other.isPlaying)
        }
    }

    /// The next video starts where this one is, to compare the two.
    func holdPlace(for item: Item) {
        guard self.item?.info.kind == .video, phase == .ready else { return }
        resume = (item.id, time, isPlaying)
    }

    func stop() {
        reset()
        detachLive()
        active.clear()
        waiting.clear()
    }

    /// Forgets the item. Its last frame stays where it is.
    private func reset() {
        token = UUID()
        if let liveRequest { PHImageManager.default().cancelImageRequest(liveRequest) }
        liveRequest = nil
        active.onChange = nil
        active.player.pause()
        if let timeObserver { active.player.removeTimeObserver(timeObserver) }
        timeObserver = nil
        if let endObserver { NotificationCenter.default.removeObserver(endObserver) }
        endObserver = nil
        readyObserver = nil
        pendingSeek = nil
        isSeeking = false
        isScrubbing = false
        guard item != nil else { return }
        item = nil
        host = nil
        time = 0
        isPlaying = false
        phase = .idle
    }

    private func detachLive() {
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

    private func loadLive(_ item: Item, isSecondTime: Bool = false) {
        guard let host else { return }
        let current = token
        let options = PHLivePhotoRequestOptions()
        options.isNetworkAccessAllowed = true
        options.progressHandler = { [weak self] _, _, _, _ in
            DispatchQueue.main.async { if let self, self.token == current { self.isLiveArriving = true } }
        }
        isLiveArriving = false
        if !isSecondTime {
            // iOS sometimes never answers. Asking once more helps then.
            Task { [weak self] in
                try? await Task.sleep(nanoseconds: 12_000_000_000)
                guard let self, self.token == current, self.phase == .loading(nil), !self.isLiveArriving else { return }
                if let old = self.liveRequest { PHImageManager.default().cancelImageRequest(old) }
                self.loadLive(item, isSecondTime: true)
                try? await Task.sleep(nanoseconds: 20_000_000_000)
                guard self.token == current, self.phase == .loading(nil), !self.isLiveArriving else { return }
                self.phase = .failed
            }
        }
        let scale = host.traitCollection.displayScale
        let pixels = CGSize(width: host.bounds.width * scale, height: host.bounds.height * scale)
        phase = .loading(nil)
        liveRequest = PHImageManager.default().requestLivePhoto(
            for: item.asset, targetSize: pixels, contentMode: .aspectFit, options: options
        ) { [weak self] live, info in
            guard info?[PHLivePhotoInfoCancelledKey] as? Bool != true else { return }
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

    /// After a failure, or to load something from iCloud after all.
    func tryAgain() {
        guard phase == .failed || phase == .inCloud, let item else { return }
        if item.info.kind == .video {
            active.load(item, allowDownload: true, isBest: needsBest)
            follow()
        } else {
            loadLive(item)
        }
    }

    /// Takes over what the active player is doing, from now on.
    private func follow() {
        let current = token
        active.onChange = { [weak self] in
            // Not in the middle of its change.
            DispatchQueue.main.async { if let self, self.token == current { self.update() } }
        }
        update()
    }

    private func update() {
        switch active.state {
        case .empty: break
        case .loading(let value): phase = .loading(value)
        case .inCloud: phase = .inCloud
        case .failed: phase = .failed
        case .ready: if phase != .ready { start() }
        }
    }

    private func start() {
        let current = token
        let player = active.player
        let view = active.view
        guard let playerItem = player.currentItem else { return }
        player.isMuted = !isSoundOn
        endObserver = NotificationCenter.default.addObserver(
            forName: .AVPlayerItemDidPlayToEndTime, object: playerItem, queue: .main
        ) { [weak self] _ in
            DispatchQueue.main.async {
                guard let self, self.token == current else { return }
                self.active.player.seek(to: .zero)
                self.resumeOrPause()
            }
        }
        timeObserver = player.addPeriodicTimeObserver(
            forInterval: CMTime(value: 1, timescale: 10), queue: .main
        ) { [weak self] now in
            DispatchQueue.main.async {
                guard let self, self.token == current, !self.isScrubbing, !self.isBusy() else { return }
                self.time = now.seconds
            }
        }
        // The still image stays visible until the first frame is there.
        view.isHidden = true
        attach(view)
        readyObserver = view.playerLayer.observe(\.isReadyForDisplay, options: [.initial, .new]) { [weak self] layer, _ in
            guard layer.isReadyForDisplay else { return }
            DispatchQueue.main.async {
                guard let self, self.token == current else { return }
                view.isHidden = false
            }
        }
        phase = .ready
        // Someone who turned this off in Settings starts videos themselves.
        isPlaying = UIAccessibility.isVideoAutoplayEnabled
        if let resume, resume.id == item?.id {
            isPlaying = resume.isPlaying
            time = resume.seconds
            player.seek(to: CMTime(seconds: resume.seconds, preferredTimescale: 600), toleranceBefore: .zero, toleranceAfter: .zero)
        }
        resume = nil
        resumeOrPause()
    }

    func togglePlaying() {
        guard phase == .ready else { return }
        isPlaying.toggle()
        resumeOrPause()
    }

    func toggleSound() { setSound(!isSoundOn) }

    private func setSound(_ isOn: Bool) {
        guard isOn != isSoundOn else { return }
        isSoundOn = isOn
        let session = AVAudioSession.sharedInstance()
        if isSoundOn {
            // Someone who asks for sound gets it, even in silent mode. Music keeps playing.
            try? session.setCategory(.playback, mode: .default, options: .mixWithOthers)
        } else {
            Self.useQuietAudio()
        }
        active.player.isMuted = !isSoundOn
        liveView.isMuted = !isSoundOn
    }

    /// One seek at a time, always to the newest position. Otherwise they pile up and lag.
    func scrub(to seconds: Double, isEditing: Bool) {
        if isEditing { active.player.pause() }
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
        let current = token
        let slack = CMTime(seconds: 0.1, preferredTimescale: 600)
        active.player.seek(
            to: CMTime(seconds: target, preferredTimescale: 600), toleranceBefore: slack, toleranceAfter: slack
        ) { [weak self] _ in
            DispatchQueue.main.async {
                guard let self, self.token == current else { return }
                self.isSeeking = false
                self.seekNext()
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
        if isPlaying, pauses.isEmpty, !isScrubbing { active.player.play() } else { active.player.pause() }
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
                if item.info.kind == .video { video(item) } else if media.phase == .failed { retry } else { live }
            }
            .font(.subheadline.monospacedDigit())
            .foregroundColor(.white)
            .frame(maxWidth: .infinity, minHeight: 44)
            // One line with a slider in it has no room for very large text.
            .dynamicTypeSize(...DynamicTypeSize.xxLarge)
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
        case .failed: retry
        case .inCloud:
            Button { media.tryAgain() } label: {
                Label("Load from iCloud", systemImage: "icloud.and.arrow.down").frame(minHeight: 44)
            }
        case .loading(let progress?):
            ProgressLine(done: progress).frame(width: 120)
            Text("Loading from iCloud").foregroundColor(.subdued)
        case .idle, .loading:
            Label(durationText(item.info.duration), systemImage: "video").foregroundColor(.subdued)
        }
    }

    private var retry: some View {
        Button { media.tryAgain() } label: {
            Label("Couldn't load. Try again", systemImage: "arrow.clockwise").frame(minHeight: 44)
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
            Image(systemName: name).frame(width: 44, height: 44).contentShape(Rectangle())
        }
        .accessibilityLabel(label)
    }
}
