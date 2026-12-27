import MapKit
import Photos
import SwiftUI

/// Looks at a photo without anything around it, to zoom in. Everything else is done in the deck.
@MainActor
enum Viewer {
    /// `media` is what plays behind it. The large view goes on from there, and hands it back.
    /// `labels` name the pages when there are only a few to compare. They then share zoom and place.
    static func open(
        _ ids: [String], at id: String, model: GalleryModel, media: MediaController? = nil, labels: [String] = [],
        onClose: @escaping (_ last: String) -> Void = { _ in }
    ) {
        guard let index = ids.firstIndex(of: id), let front = Presenter.front else { return }
        let state = ViewerState(ids: ids, index: index) { model.item($0) }
        state.labels = labels
        state.keepsPlace = !labels.isEmpty
        state.media.needsBest = !labels.isEmpty
        state.origin = media
        if let media {
            state.media.carryOn(from: media)
            // Someone who puts an item in the trash and moves on can't get back to it, just like when swiping.
            state.isHidden = { [weak model] in model?.isQueued($0) ?? false }
        }
        let host = UIHostingController(rootView: ViewerView(model: model, state: state, onClose: onClose))
        host.modalPresentationStyle = .fullScreen
        host.view.backgroundColor = .black
        host.modalTransitionStyle = .crossDissolve
        state.close = { [weak host] in
            AppDelegate.allowLandscape(false)
            host?.dismiss(animated: true)
        }
        AppDelegate.allowLandscape(true)
        front.present(host, animated: true)
    }
}

@MainActor
final class ViewerState: ObservableObject {
    let ids: [String]
    let item: (String) -> Item?
    @Published var index: Int
    var labels: [String] = []
    /// The next page shows the same part of the picture, and the same moment of a video.
    var keepsPlace = false
    /// Pages to leave out from now on.
    var isHidden: (String) -> Bool = { _ in false }
    /// The player of the screen behind.
    var origin: MediaController?
    @Published var showsControls = true
    let media = MediaController()
    var close: () -> Void = {}
    /// Goes to another page without swiping.
    var go: (Int) -> Void = { _ in }
    var id: String { ids[index] }

    init(ids: [String], index: Int, item: @escaping (String) -> Item?) {
        self.ids = ids
        self.item = item
        self.index = index
    }
}

struct ViewerView: View {
    @ObservedObject var model: GalleryModel
    @ObservedObject var state: ViewerState
    let onClose: (String) -> Void
    @Environment(\.verticalSizeClass) private var height
    @Environment(\.scenePhase) private var scenePhase

    var body: some View {
        ZStack {
            Color.black.ignoresSafeArea()
            Pager(state: state).ignoresSafeArea()
            if let item = model.item(state.id) {
                VStack(spacing: 0) {
                    top(item)
                    Spacer()
                    bottom
                }
                .opacity(state.showsControls ? 1 : 0)
                .animation(.easeInOut(duration: 0.2), value: state.showsControls)
            }
        }
        .foregroundColor(.white)
        .preferredColorScheme(.dark)
        .appFont()
        .statusBarHidden(!state.showsControls)
        .onChange(of: scenePhase) { _, phase in state.media.pause(phase != .active, for: .background) }
        .onDisappear {
            AppDelegate.allowLandscape(false)
            onClose(state.id)
            if let origin = state.origin { origin.carryOn(from: state.media) }
            if state.origin == nil { state.media.close() } else { state.media.stop() }
        }
        .accessibilityAction(.escape) { state.close() }
    }

    private func top(_ item: Item) -> some View {
        let isQueued = model.isQueued(item.id)
        let isFavourite = model.isFavourite(item)
        return HStack(spacing: 8) {
            Button { state.close() } label: { round("chevron.down") }
                .accessibilityLabel("Close")
                .accessibilityIdentifier("closeViewer")
            Spacer()
            VStack(spacing: 1) {
                Text(item.moment).font(.headline).lineLimit(1).minimumScaleFactor(0.7)
                if state.ids.count > 1 {
                    Text("\((state.index + 1).formatted()) of \(state.ids.count.formatted())")
                        .font(.caption.monospacedDigit()).opacity(0.75)
                }
            }
            .accessibilityElement(children: .combine)
            .accessibilityIdentifier("viewerDate")
            Spacer()
            Button {
                Haptics.tick()
                model.setFavourite(!isFavourite, for: [item])
            } label: { round(isFavourite ? "heart.fill" : "heart") }
                .accessibilityLabel(isFavourite ? "Remove from favourites" : "Favourite")
                .accessibilityIdentifier("viewerFavourite")
            // Zooming in is often what decides it.
            Button {
                Haptics.tick()
                if isQueued { Task { await model.putBack([item]) } } else { model.setQueued(true, for: [item]) }
            } label: { round(isQueued ? "trash.fill" : "trash", isOn: isQueued) }
                .accessibilityLabel(isQueued ? "Take out of the trash" : "Move to the trash")
                .accessibilityIdentifier("viewerChute")
        }
        .padding(.horizontal, 12)
        // Held sideways, there is no status bar to keep a distance.
        .padding(.top, height == .compact ? 12 : 0)
        .padding(.bottom, 24)
        .background {
            LinearGradient(colors: [.black.opacity(0.7), .clear], startPoint: .top, endPoint: .bottom)
                .ignoresSafeArea()
                .allowsHitTesting(false)
        }
    }

    private func round(_ name: String, isOn: Bool = false) -> some View {
        Image(systemName: name).font(.headline).frame(width: 44, height: 44)
            .background(isOn ? Color.deletion : .black.opacity(0.4), in: Circle())
    }

    private var bottom: some View {
        VStack(spacing: 10) {
            if !state.labels.isEmpty { names } else if let item = model.item(state.id), item.info.kind == .video {
                VideoStateButton(item: item, model: model)
            }
            MediaBar(media: state.media).padding(.horizontal, 16)
            // Held sideways, the photo needs the room.
            if state.ids.count > 1, state.labels.isEmpty, height != .compact {
                FilmStrip(
                    ids: state.ids, index: state.index, item: state.item, isDimmed: { model.isQueued($0) && state.origin != nil }
                ) { state.go($0) }
                    .frame(height: FilmStrip.height)
            }
        }
            .padding(.top, 32)
            .padding(.bottom, 8)
            .background {
                LinearGradient(colors: [.clear, .black.opacity(0.8)], startPoint: .top, endPoint: .bottom)
                    .ignoresSafeArea()
                    .allowsHitTesting(false)
            }
    }

    private var names: some View {
        HStack(spacing: 4) {
            ForEach(Array(state.labels.enumerated()), id: \.offset) { index, name in
                Button { state.go(index) } label: {
                    Text(name).font(.subheadline.weight(.semibold)).lineLimit(1).minimumScaleFactor(0.7)
                        .foregroundColor(index == state.index ? .ink : .white)
                        .padding(.horizontal, 16).frame(minHeight: 40)
                        .background(index == state.index ? .white : .clear, in: Capsule())
                        .contentShape(Capsule())
                }
                .accessibilityAddTraits(index == state.index ? .isSelected : [])
                .accessibilityIdentifier("compare-\(name)")
            }
        }
        .padding(3)
        .background(.black.opacity(0.6), in: Capsule())
        .dynamicTypeSize(...DynamicTypeSize.xxLarge)
    }
}

// MARK: Pages

/// Makes a page only when it is needed, so the number of photos doesn't matter.
struct Pager: UIViewControllerRepresentable {
    let state: ViewerState

    func makeCoordinator() -> Coordinator { Coordinator(state: state) }

    func makeUIViewController(context: Context) -> UIPageViewController {
        let pager = UIPageViewController(
            transitionStyle: .scroll, navigationOrientation: .horizontal, options: [.interPageSpacing: 20])
        let coordinator = context.coordinator
        pager.dataSource = coordinator
        pager.delegate = coordinator
        if let first = coordinator.page(state.index) {
            pager.setViewControllers([first], direction: .forward, animated: false)
            Task { @MainActor in coordinator.play(first) }
        }
        coordinator.addDrag(to: pager)
        return pager
    }

    func updateUIViewController(_ pager: UIPageViewController, context: Context) {}

    @MainActor
    final class Coordinator: NSObject, UIPageViewControllerDataSource, UIPageViewControllerDelegate,
        UIGestureRecognizerDelegate {
        let state: ViewerState
        private weak var pager: UIPageViewController?

        init(state: ViewerState) { self.state = state }

        private func go(to index: Int) {
            guard let pager, index != state.index, !state.isHidden(state.ids[index]), let page = page(index) else { return }
            handOver(to: page)
            // Without movement, two similar photos can be compared like a flip book.
            pager.setViewControllers([page], direction: .forward, animated: false)
            state.index = index
            play(page)
        }

        fileprivate func page(_ index: Int) -> PageController? {
            guard state.ids.indices.contains(index), let item = state.item(state.ids[index]) else { return nil }
            let page = PageController(item: item, index: index)
            page.onTap = { [weak state] in state?.showsControls.toggle() }
            return page
        }

        /// Zooming in on the same face in several photos would otherwise start again with every photo.
        private func handOver(to page: PageController) {
            guard state.keepsPlace, let current = pager?.viewControllers?.first as? PageController, current !== page else { return }
            page.place = current.place
        }

        fileprivate func play(_ page: PageController) {
            if state.keepsPlace { state.media.holdPlace(for: page.item) }
            // Two videos to compare are both kept ready.
            let next = state.keepsPlace && state.ids.count == 2 ? state.item(state.ids[1 - page.index]) : nil
            state.media.show(page.item, in: page.mediaHost, next: next)
        }

        func pageViewController(
            _ pager: UIPageViewController, viewControllerBefore controller: UIViewController
        ) -> UIViewController? {
            guard let index = (controller as? PageController)?.index else { return nil }
            return state.ids[..<index].lastIndex { !state.isHidden($0) }.flatMap(page)
        }

        func pageViewController(
            _ pager: UIPageViewController, viewControllerAfter controller: UIViewController
        ) -> UIViewController? {
            guard let index = (controller as? PageController)?.index else { return nil }
            return state.ids[(index + 1)...].firstIndex { !state.isHidden($0) }.flatMap(page)
        }

        func pageViewController(_ pager: UIPageViewController, willTransitionTo pending: [UIViewController]) {
            if let page = pending.first as? PageController { handOver(to: page) }
        }

        func pageViewController(
            _ pager: UIPageViewController, didFinishAnimating finished: Bool,
            previousViewControllers: [UIViewController], transitionCompleted: Bool
        ) {
            guard transitionCompleted, let page = pager.viewControllers?.first as? PageController else { return }
            state.index = page.index
            play(page)
            // The pager still holds the page that was left. If that one is in the trash, it has to go.
            if let old = previousViewControllers.first as? PageController, state.isHidden(old.item.id) {
                DispatchQueue.main.async { [weak self, weak pager] in
                    guard let self, let pager, pager.viewControllers?.first === page, !self.isTurning(pager) else { return }
                    pager.setViewControllers([page], direction: .forward, animated: false)
                }
            }
        }

        private func isTurning(_ pager: UIPageViewController) -> Bool {
            pager.view.subviews.contains { ($0 as? UIScrollView)?.isTracking == true }
        }

        // MARK: Drag down to close

        func addDrag(to pager: UIPageViewController) {
            self.pager = pager
            state.go = { [weak self] in self?.go(to: $0) }
            let pan = UIPanGestureRecognizer(target: self, action: #selector(dragged))
            pan.maximumNumberOfTouches = 1
            pan.delegate = self
            pager.view.addGestureRecognizer(pan)
        }

        func gestureRecognizerShouldBegin(_ gesture: UIGestureRecognizer) -> Bool {
            guard let pan = gesture as? UIPanGestureRecognizer,
                  let page = pager?.viewControllers?.first as? PageController else { return true }
            let speed = pan.velocity(in: pager?.view)
            return !page.isZoomed && speed.y > 0 && speed.y > 1.5 * abs(speed.x)
        }

        @objc private func dragged(_ pan: UIPanGestureRecognizer) {
            guard let view = (pager?.viewControllers?.first as? PageController)?.view else { return }
            let way = pan.translation(in: pager?.view)
            switch pan.state {
            case .changed:
                let scale = 1 - 0.25 * max(0, min(1, way.y / 400))
                view.transform = CGAffineTransform(translationX: way.x, y: way.y).scaledBy(x: scale, y: scale)
            case .ended where way.y + pan.velocity(in: pager?.view).y * 0.2 > 150:
                state.close()
            case .ended, .cancelled, .failed:
                UIView.animate(withDuration: 0.35, delay: 0, usingSpringWithDamping: 0.85, initialSpringVelocity: 0) {
                    view.transform = .identity
                }
            default: break
            }
        }
    }
}

private final class PageController: UIViewController {
    let item: Item
    let index: Int
    var onTap: () -> Void = {}
    var mediaHost: UIView { zoom.imageView }
    var isZoomed: Bool { zoom.zoomScale > 1.01 }

    private let zoom: ZoomScrollView
    private var requests: [PictureRequest] = []
    private var bestWidth: CGFloat = 0
    private var isSharp = false
    private let note = UIButton(configuration: .filled())
    private var hasFailed = false

    /// Which part of the picture is on screen.
    var place: ZoomScrollView.Place? {
        get { isZoomed ? zoom.place : nil }
        set { zoom.show(newValue) }
    }

    init(item: Item, index: Int) {
        self.item = item
        self.index = index
        zoom = ZoomScrollView(aspect: CGSize(width: max(1, item.asset.pixelWidth), height: max(1, item.asset.pixelHeight)))
        super.init(nibName: nil, bundle: nil)
    }

    required init?(coder: NSCoder) { fatalError("Not used from a storyboard") }

    override func loadView() {
        view = UIView()
        zoom.frame = view.bounds
        zoom.autoresizingMask = [.flexibleWidth, .flexibleHeight]
        view.addSubview(zoom)
        note.configuration?.cornerStyle = .capsule
        note.configuration?.imagePadding = 8
        note.configuration?.baseBackgroundColor = UIColor(white: 0, alpha: 0.75)
        note.configuration?.baseForegroundColor = .white
        note.isHidden = true
        note.accessibilityIdentifier = "viewerNote"
        note.addAction(UIAction { [weak self] _ in self?.tryAgain() }, for: .touchUpInside)
        note.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(note)
        NSLayoutConstraint.activate([
            note.centerXAnchor.constraint(equalTo: view.centerXAnchor),
            note.centerYAnchor.constraint(equalTo: view.centerYAnchor),
            note.widthAnchor.constraint(lessThanOrEqualTo: view.widthAnchor, constant: -40),
            note.heightAnchor.constraint(greaterThanOrEqualToConstant: 44),
        ])
    }

    /// A preview could pass for a blurry photo, so it says when there is more to come or something went wrong.
    private func say(_ text: String?, canRetry: Bool = false) {
        note.isHidden = text == nil
        note.isUserInteractionEnabled = canRetry
        note.configuration?.title = text
        note.configuration?.image = canRetry ? UIImage(systemName: "arrow.clockwise") : nil
    }

    private func tryAgain() {
        guard hasFailed else { return }
        hasFailed = false
        say(nil)
        request(side: isSharp ? 4096 : 1800)
    }

    override func viewDidLoad() {
        super.viewDidLoad()
        zoom.isAccessibilityElement = true
        zoom.accessibilityIdentifier = "viewerPhoto"
        zoom.accessibilityLabel = item.spoken
        zoom.onTap = { [weak self] in self?.onTap() }
        // Large images only when they are looked at closely. Each one can take 50 MB.
        zoom.onZoom = { [weak self] in
            guard let self, !self.isSharp, self.item.info.kind != .video else { return }
            self.isSharp = true
            self.request(side: 4096)
        }
        request(side: 1800)
    }

    override func viewWillAppear(_ animated: Bool) {
        super.viewWillAppear(animated)
        if requests.isEmpty { request(side: 1800) }
    }

    override func viewDidDisappear(_ animated: Bool) {
        super.viewDidDisappear(animated)
        requests.forEach { $0.cancel() }
        requests = []
        zoom.show(nil)
        if isSharp {
            isSharp = false
            bestWidth = 0
            zoom.imageView.image = nil
        }
    }

    private func request(side: CGFloat) {
        let options = PHImageRequestOptions()
        options.isNetworkAccessAllowed = true
        let request = PictureRequest(
            item.asset, size: CGSize(width: side, height: side), mode: .aspectFit, options: options
        ) { [weak self] image, info in
            guard let self else { return }
            let isDraft = info[PHImageResultIsDegradedKey] as? Bool == true
            // The player tells about a video.
            if self.item.info.kind != .video {
                self.hasFailed = !isDraft && image == nil
                if self.hasFailed {
                    self.say("Couldn't load the full photo. Try again", canRetry: true)
                } else {
                    self.say(isDraft && info[PHImageResultIsInCloudKey] as? Bool == true ? "Loading the full photo from iCloud…" : nil)
                }
            }
            // A late small image must not replace a sharp one.
            guard let image, image.size.width * image.scale >= self.bestWidth else { return }
            self.bestWidth = image.size.width * image.scale
            self.zoom.imageView.image = image
        }
        requests.append(request)
        request.start()
    }
}

private final class ZoomScrollView: UIScrollView, UIScrollViewDelegate {
    /// How far it is zoomed in, and which point of the picture is in the middle, from 0 to 1.
    struct Place {
        let scale: CGFloat
        let centre: CGPoint
    }

    let imageView = UIImageView()
    private var wanted: Place?
    var onTap: () -> Void = {}
    var onZoom: () -> Void = {}
    private let aspect: CGSize
    private var laidOut = CGSize.zero

    init(aspect: CGSize) {
        self.aspect = aspect
        super.init(frame: .zero)
        delegate = self
        maximumZoomScale = 6
        showsHorizontalScrollIndicator = false
        showsVerticalScrollIndicator = false
        contentInsetAdjustmentBehavior = .never
        imageView.contentMode = .scaleAspectFit
        imageView.isUserInteractionEnabled = true
        addSubview(imageView)
        let double = UITapGestureRecognizer(target: self, action: #selector(toggleZoom))
        double.numberOfTapsRequired = 2
        addGestureRecognizer(double)
        let single = UITapGestureRecognizer(target: self, action: #selector(tapped))
        single.require(toFail: double)
        addGestureRecognizer(single)
    }

    required init?(coder: NSCoder) { fatalError("Not used from a storyboard") }

    override func layoutSubviews() {
        super.layoutSubviews()
        if bounds.size != laidOut, bounds.width > 0 {
            laidOut = bounds.size
            zoomScale = 1
            let fit = min(bounds.width / aspect.width, bounds.height / aspect.height)
            imageView.frame.size = CGSize(width: aspect.width * fit, height: aspect.height * fit)
            contentSize = imageView.frame.size
        }
        // Stays centred while it is smaller than the screen.
        imageView.frame.origin = CGPoint(
            x: max(0, (bounds.width - imageView.frame.width) / 2),
            y: max(0, (bounds.height - imageView.frame.height) / 2))
        if let wanted, bounds.width > 0 {
            self.wanted = nil
            zoomScale = wanted.scale
            let size = imageView.frame.size
            contentOffset = CGPoint(
                x: max(0, min(size.width - bounds.width, wanted.centre.x * size.width - bounds.width / 2)),
                y: max(0, min(size.height - bounds.height, wanted.centre.y * size.height - bounds.height / 2)))
            onZoom()
        }
    }

    var place: Place {
        let frame = imageView.frame
        return Place(scale: zoomScale, centre: CGPoint(
            x: (bounds.midX - frame.minX) / max(1, frame.width), y: (bounds.midY - frame.minY) / max(1, frame.height)))
    }

    /// Nil shows all of it.
    func show(_ place: Place?) {
        wanted = place
        if place == nil { setZoomScale(1, animated: false) } else { setNeedsLayout() }
    }

    func viewForZooming(in scrollView: UIScrollView) -> UIView? { imageView }
    func scrollViewWillBeginZooming(_ scrollView: UIScrollView, with view: UIView?) { onZoom() }

    @objc private func tapped() { onTap() }

    @objc private func toggleZoom(_ tap: UITapGestureRecognizer) {
        if zoomScale > 1 { return setZoomScale(1, animated: true) }
        onZoom()
        let point = tap.location(in: imageView)
        let size = CGSize(width: bounds.width / 3, height: bounds.height / 3)
        zoom(to: CGRect(x: point.x - size.width / 2, y: point.y - size.height / 2,
                        width: size.width, height: size.height), animated: true)
    }
}

// MARK: Info

struct InfoView: View {
    let item: Item
    let model: GalleryModel
    @ObservedObject private var videos: VideoStates
    @State private var name: String?
    @State private var bytes: Int64?
    @State private var frameRate: String?
    @State private var notes = VideoLibrary.Notes()
    @Environment(\.dismiss) private var dismiss

    init(item: Item, model: GalleryModel) {
        self.item = item
        self.model = model
        videos = model.videos
    }

    var body: some View {
        NavigationStack {
            List {
                Section {
                    row("Date", item.day)
                    if let time = item.time { row("Time", time) }
                    if let name { row("Name", name) }
                    row("Dimensions", "\(item.asset.pixelWidth) × \(item.asset.pixelHeight)")
                    if item.info.kind == .video {
                        row("Length", durationText(item.info.duration))
                        row("Frame rate", frameRate ?? "…")
                    }
                    if let bytes { row("Size", "About \(sizeText(bytes))") }
                    if !notes.caption.isEmpty { row("Caption", notes.caption) }
                    if !notes.keywords.isEmpty { row("Keywords", notes.keywords.joined(separator: ", ")) }
                    if notes.stars > 0 { row("Stars", notes.stars.formatted()) }
                    if let state = videos.state(of: item) { row("Compression", state.text(for: item.asset)) }
                }
                .listRowBackground(Color.surface)
                if let coordinate = item.asset.location?.coordinate {
                    Section("Place") {
                        Map(initialPosition: .region(MKCoordinateRegion(
                            center: coordinate, latitudinalMeters: 2000, longitudinalMeters: 2000))
                        ) { Marker("", coordinate: coordinate) }
                            .frame(height: 200)
                            .listRowInsets(EdgeInsets())
                    }
                }
            }
            .scrollContentBackground(.hidden)
            .background(Color.canvas.ignoresSafeArea())
            .navigationTitle("Info")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .cancellationAction) { Button("Close") { dismiss() } } }
        }
        .preferredColorScheme(.dark)
        .appFont()
        .presentationDetents([.medium, .large])
        .task {
            let asset = item.asset
            name = await Aside.run {
                PHAssetResource.assetResources(for: asset).first { $0.type == .photo || $0.type == .video }?.originalFilename
            }
            bytes = await SizeIndex.shared.sizes(of: [asset])[item.id]
        }
        .task { await videos.look(at: [item]) }
        .task { notes = await VideoLibrary.notes(of: item.id) }
        .task {
            guard item.info.kind == .video else { return }
            let rate = await VideoLibrary.frameRate(of: item.asset, allowDownload: true).flatMap(frameRateText)
            let isSlow = item.asset.mediaSubtypes.contains(.videoHighFrameRate)
            frameRate = rate.map { isSlow ? "\($0), slow motion" : $0 } ?? "Unknown"
        }
    }

    private func row(_ title: String, _ value: String) -> some View {
        HStack {
            Text(title).foregroundColor(.subdued)
            Spacer()
            Text(value).multilineTextAlignment(.trailing)
        }
        .accessibilityElement(children: .combine)
    }
}
