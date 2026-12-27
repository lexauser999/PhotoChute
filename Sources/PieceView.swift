import AVFoundation
import SwiftUI

/// Short pieces of a video beside their smaller versions, at the same moment and with the same zoom.
struct PieceView: View {
    struct Choice: Identifiable {
        let id: String
        let title: String
        let text: String
        let url: URL
    }

    let original: AVAsset
    let choices: [Choice]
    @State var index: Int
    @State private var isPlaying = true
    @Environment(\.dismiss) private var dismiss
    @Environment(\.scenePhase) private var scenePhase

    var body: some View {
        ZStack {
            Color.black.ignoresSafeArea()
            PiecePlayer(original: original, copy: choices[index].url, isPlaying: isPlaying && scenePhase == .active).ignoresSafeArea()
            VStack(spacing: 12) {
                HStack(alignment: .top) {
                    Button { dismiss() } label: {
                        Image(systemName: "chevron.down").font(.headline).frame(width: 44, height: 44)
                            .background(.black.opacity(0.6), in: Circle())
                    }
                    .accessibilityLabel("Close")
                    .accessibilityIdentifier("closePieces")
                    Spacer()
                    VStack(spacing: 2) {
                        Text("Original  |  \(choices[index].title)").font(.headline)
                        Text(choices[index].text).font(.subheadline).foregroundColor(.white.opacity(0.75))
                    }
                    .lineLimit(1).minimumScaleFactor(0.7)
                    .padding(.horizontal, 16).padding(.vertical, 4)
                    .frame(minHeight: 44)
                    // Zoomed in, there may be anything behind it, and the line as well.
                    .background(.black.opacity(0.6), in: Capsule())
                    .accessibilityElement(children: .combine)
                    .accessibilityIdentifier("piecesTitle")
                    Spacer()
                    Button { isPlaying.toggle() } label: {
                        Image(systemName: isPlaying ? "pause.fill" : "play.fill").font(.headline).frame(width: 44, height: 44)
                            .background(.black.opacity(0.6), in: Circle())
                    }
                    .accessibilityLabel(isPlaying ? "Pause" : "Play")
                    .accessibilityIdentifier("piecesPlay")
                }
                Spacer()
                Text("Drag the line, and zoom in to look closely").font(.footnote).foregroundColor(.white.opacity(0.85))
                    .padding(.horizontal, 12).padding(.vertical, 5).background(.black.opacity(0.6), in: Capsule())
                if choices.count > 1 {
                    HStack(spacing: 4) {
                        ForEach(Array(choices.enumerated()), id: \.offset) { place, choice in
                            Button { index = place } label: {
                                Text(choice.title).font(.subheadline.weight(.semibold)).lineLimit(1).minimumScaleFactor(0.7)
                                    .foregroundColor(place == index ? .ink : .white)
                                    .padding(.horizontal, 14).frame(minHeight: 40)
                                    .background(place == index ? .white : .clear, in: Capsule())
                                    .contentShape(Capsule())
                            }
                            .accessibilityAddTraits(place == index ? .isSelected : [])
                            .accessibilityIdentifier("piece-\(choice.id)")
                        }
                    }
                    .padding(3)
                    .background(.black.opacity(0.6), in: Capsule())
                }
            }
            .padding(.horizontal, 12)
            .padding(.bottom, 12)
            .dynamicTypeSize(...DynamicTypeSize.xxLarge)
        }
        .foregroundColor(.white)
        .preferredColorScheme(.dark)
        .appFont()
    }
}

private struct PiecePlayer: UIViewControllerRepresentable {
    let original: AVAsset
    let copy: URL
    let isPlaying: Bool

    func makeUIViewController(context: Context) -> PieceController { PieceController(original) }

    func updateUIViewController(_ controller: PieceController, context: Context) {
        controller.show(copy)
        controller.play(isPlaying)
    }

    static func dismantleUIViewController(_ controller: PieceController, coordinator: ()) { controller.close() }
}

/// The original on the left of a line, the copy on the right of it.
private final class PieceController: UIViewController, UIScrollViewDelegate {
    private let players = [AVPlayer(), AVPlayer()]
    private let layers = [AVPlayerLayer(), AVPlayerLayer()]
    private let scroll = UIScrollView()
    private let picture = UIView()
    /// Shows only what is on the right of the line.
    private let window = UIView()
    private let line = UIView()
    private let handle = UIView()
    private var size = CGSize(width: 16, height: 9)
    /// Where the line is, from 0 to 1.
    private var share: CGFloat = 0.5
    private var copy: URL?
    private var wantsToPlay = false
    private var laidOut = CGSize.zero
    private var starting: Task<Void, Never>?
    private var endObserver: NSObjectProtocol?

    init(_ original: AVAsset) {
        super.init(nibName: nil, bundle: nil)
        for (player, layer) in zip(players, layers) {
            player.isMuted = true
            player.actionAtItemEnd = .pause
            // Both have to start at the same moment, so neither may wait on its own.
            player.automaticallyWaitsToMinimizeStalling = false
            layer.player = player
            layer.videoGravity = .resize
        }
        let item = AVPlayerItem(asset: original)
        players[0].replaceCurrentItem(with: item)
        endObserver = NotificationCenter.default.addObserver(
            forName: .AVPlayerItemDidPlayToEndTime, object: item, queue: .main
        ) { [weak self] _ in MainActor.assumeIsolated { self?.start(at: .zero) } }
        Task {
            guard let track = try? await original.loadTracks(withMediaType: .video).first,
                  let (size, turn) = try? await track.load(.naturalSize, .preferredTransform) else { return }
            let shown = CGRect(origin: .zero, size: size).applying(turn).size
            guard shown.width != 0, shown.height != 0 else { return }
            self.size = CGSize(width: abs(shown.width), height: abs(shown.height))
            laidOut = .zero
            view.setNeedsLayout()
        }
    }

    required init?(coder: NSCoder) { fatalError("Not used from a storyboard") }

    override func viewDidLoad() {
        super.viewDidLoad()
        scroll.delegate = self
        scroll.maximumZoomScale = 8
        scroll.showsVerticalScrollIndicator = false
        scroll.showsHorizontalScrollIndicator = false
        scroll.contentInsetAdjustmentBehavior = .never
        view.addSubview(scroll)
        scroll.addSubview(picture)
        picture.layer.addSublayer(layers[0])
        window.clipsToBounds = true
        window.layer.addSublayer(layers[1])
        picture.addSubview(window)
        line.backgroundColor = .white
        line.isUserInteractionEnabled = false
        view.addSubview(line)
        handle.isAccessibilityElement = true
        handle.accessibilityLabel = "Line between original and smaller"
        handle.accessibilityIdentifier = "piecesLine"
        let arrows = UIImageView(image: UIImage(systemName: "arrow.left.and.right"))
        arrows.tintColor = .black
        arrows.contentMode = .center
        // Easier to hit than it looks.
        arrows.frame = CGRect(x: 8, y: 8, width: 34, height: 34)
        arrows.backgroundColor = .white
        arrows.layer.cornerRadius = 17
        arrows.clipsToBounds = true
        arrows.preferredSymbolConfiguration = UIImage.SymbolConfiguration(pointSize: 13, weight: .bold)
        handle.addSubview(arrows)
        view.addSubview(handle)
        let pan = UIPanGestureRecognizer(target: self, action: #selector(dragged))
        handle.addGestureRecognizer(pan)
        let double = UITapGestureRecognizer(target: self, action: #selector(toggleZoom))
        double.numberOfTapsRequired = 2
        scroll.addGestureRecognizer(double)
    }

    override func viewDidLayoutSubviews() {
        super.viewDidLayoutSubviews()
        if view.bounds.size != laidOut, view.bounds.width > 0 {
            laidOut = view.bounds.size
            scroll.frame = view.bounds
            scroll.zoomScale = 1
            let fit = min(laidOut.width / size.width, laidOut.height / size.height)
            picture.frame = CGRect(x: 0, y: 0, width: size.width * fit, height: size.height * fit)
            scroll.contentSize = picture.frame.size
            centre()
        }
        divide()
    }

    private func centre() {
        picture.frame.origin = CGPoint(
            x: max(0, (scroll.bounds.width - picture.frame.width) / 2), y: max(0, (scroll.bounds.height - picture.frame.height) / 2))
    }

    /// The line stays where it is on the screen, whatever part of the picture is under it.
    private func divide() {
        let x = view.bounds.width * share
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        line.frame = CGRect(x: x - 1, y: 0, width: 2, height: view.bounds.height)
        handle.frame = CGRect(x: x - 25, y: view.bounds.height * 0.72, width: 50, height: 50)
        let bounds = picture.bounds
        let place = max(0, min(bounds.width, view.convert(CGPoint(x: x, y: 0), to: picture).x))
        window.frame = CGRect(x: place, y: 0, width: bounds.width - place, height: bounds.height)
        layers[0].frame = bounds
        layers[1].frame = CGRect(x: -place, y: 0, width: bounds.width, height: bounds.height)
        CATransaction.commit()
    }

    func viewForZooming(in scrollView: UIScrollView) -> UIView? { picture }
    func scrollViewDidScroll(_ scrollView: UIScrollView) { divide() }

    func scrollViewDidZoom(_ scrollView: UIScrollView) {
        centre()
        divide()
    }

    @objc private func dragged(_ pan: UIPanGestureRecognizer) {
        share = max(0, min(1, pan.location(in: view).x / max(1, view.bounds.width)))
        divide()
    }

    @objc private func toggleZoom(_ tap: UITapGestureRecognizer) {
        if scroll.zoomScale > 1 { return scroll.setZoomScale(1, animated: true) }
        let point = tap.location(in: picture)
        let size = CGSize(width: scroll.bounds.width / 4, height: scroll.bounds.height / 4)
        scroll.zoom(to: CGRect(x: point.x - size.width / 2, y: point.y - size.height / 2, width: size.width, height: size.height), animated: true)
    }

    // MARK: Playing

    func show(_ url: URL) {
        guard url != copy else { return }
        copy = url
        players[1].replaceCurrentItem(with: AVPlayerItem(url: url))
        start(at: players[0].currentTime())
    }

    func play(_ isOn: Bool) {
        guard isOn != wantsToPlay else { return }
        wantsToPlay = isOn
        start(at: players[0].currentTime())
    }

    /// Brings both to the same moment, and then lets them go together.
    private func start(at time: CMTime) {
        starting?.cancel()
        starting = Task {
            players.forEach { $0.pause() }
            for player in players {
                for _ in 0..<100 where player.currentItem?.status != .readyToPlay {
                    try? await Task.sleep(nanoseconds: 50_000_000)
                    if Task.isCancelled { return }
                }
                _ = await player.seek(to: time, toleranceBefore: .zero, toleranceAfter: .zero)
                if Task.isCancelled { return }
            }
            guard wantsToPlay else { return }
            let now = CMClockGetTime(CMClockGetHostTimeClock()) + CMTime(value: 1, timescale: 10)
            for player in players where player.currentItem?.status == .readyToPlay { player.setRate(1, time: time, atHostTime: now) }
        }
    }

    func close() {
        starting?.cancel()
        if let endObserver { NotificationCenter.default.removeObserver(endObserver) }
        for player in players {
            player.pause()
            player.replaceCurrentItem(with: nil)
        }
    }
}
