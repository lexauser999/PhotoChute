import MapKit
import Photos
import SwiftUI

/// Opens photos full screen, from any screen.
@MainActor
enum Viewer {
    /// `source` returns the tile a photo grows out of and shrinks back into.
    static func open(
        _ ids: [String], at id: String, model: GalleryModel,
        source: ((String) -> UIView?)? = nil, onClose: @escaping (String) -> Void = { _ in }
    ) {
        guard let index = ids.firstIndex(of: id), let front = Presenter.front else { return }
        let state = ViewerState(ids: ids, index: index)
        var hasTransition = false
        let host = UIHostingController(rootView: ViewerView(model: model, state: state, onClose: onClose))
        host.modalPresentationStyle = .fullScreen
        host.view.backgroundColor = .black
        if #available(iOS 18, *), let source {
            // Also lets a downward drag close it.
            host.preferredTransition = .zoom { _ in source(state.id) }
            hasTransition = true
        }
        state.needsOwnDrag = !hasTransition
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
    /// Changes when someone goes to a month that wasn't part of what they were looking at.
    @Published private(set) var ids: [String]
    @Published var index: Int
    @Published var showsControls = true
    let media = MediaController()
    var needsOwnDrag = false
    var close: () -> Void = {}
    /// Set by the pager.
    var showPage: (Int) -> Void = { _ in }
    var id: String { ids[index] }

    func jump(to id: String, orWithin others: [String]) {
        if !ids.contains(id) { ids = others }
        guard let new = ids.firstIndex(of: id) else { return }
        index = new
        showPage(new)
    }

    init(ids: [String], index: Int) {
        self.ids = ids
        self.index = index
    }
}

struct ViewerView: View {
    @ObservedObject var model: GalleryModel
    @ObservedObject var state: ViewerState
    let onClose: (String) -> Void
    @State private var showsInfo = false
    @State private var showsMonth = false
    @State private var showsShrink = false
    @Environment(\.scenePhase) private var scenePhase

    var body: some View {
        ZStack {
            Color.black.ignoresSafeArea()
            Pager(model: model, state: state).ignoresSafeArea()
            if let item = model.item(state.id) {
                VStack(spacing: 0) {
                    top(item)
                    Spacer()
                    bottom(item)
                }
                .opacity(state.showsControls ? 1 : 0)
                .animation(.easeInOut(duration: 0.2), value: state.showsControls)
            }
        }
        .foregroundColor(.white)
        .preferredColorScheme(.dark)
        .statusBarHidden(!state.showsControls)
        .sheet(isPresented: $showsInfo) {
            if let item = model.item(state.id) { InfoView(item: item) }
        }
        .sheet(isPresented: $showsShrink) {
            if let item = model.item(state.id) { ShrinkView(item: item, model: model) }
        }
        .onChange(of: showsShrink) { state.media.pause($0, for: .covered) }
        .sheet(isPresented: $showsMonth) {
            if let item = model.item(state.id) {
                let scope = Scope.month(item.info.month)
                JumpSheet(model: model, scope: scope, current: item.id) {
                    state.jump(to: $0.id, orWithin: model.items(in: scope).map(\.id))
                }
            }
        }
        .onChange(of: showsMonth) { state.media.pause($0, for: .covered) }
        .onChange(of: scenePhase) { state.media.pause($0 != .active, for: .background) }
        .onDisappear {
            AppDelegate.allowLandscape(false)
            state.media.stop()
            onClose(state.id)
        }
        .accessibilityAction(.escape) { state.close() }
    }

    private func top(_ item: Item) -> some View {
        ZStack {
            Button { showsMonth = true } label: {
                VStack(spacing: 1) {
                    JumpTitle(text: item.day)
                    HStack(spacing: 0) {
                        Text([item.time, state.ids.count > 1 ? "\((state.index + 1).formatted()) of \(state.ids.count.formatted())" : nil]
                            .compactMap { $0 }.joined(separator: "  ·  "))
                        FileSizeText(item: item, before: "  ·  ")
                    }
                    .font(.caption.monospacedDigit()).opacity(0.75)
                }
                .frame(minHeight: 44)
                .contentShape(Rectangle())
            }
            .accessibilityElement(children: .combine)
            .accessibilityHint("Shows all of \(item.info.month.title)")
            .accessibilityIdentifier("viewerDate")
            .padding(.horizontal, 60)
            HStack {
                Button { state.close() } label: {
                    Image(systemName: "chevron.left").font(.headline).frame(width: 44, height: 44)
                        .background(.black.opacity(0.4), in: Circle())
                }
                .accessibilityLabel("Close")
                .accessibilityIdentifier("closeViewer")
                Spacer()
            }
        }
        .padding(.horizontal, 12)
        .padding(.bottom, 24)
        .background {
            LinearGradient(colors: [.black.opacity(0.7), .clear], startPoint: .top, endPoint: .bottom)
                .ignoresSafeArea()
                .allowsHitTesting(false)
        }
    }

    private func bottom(_ item: Item) -> some View {
        let isFavourite = model.isFavourite(item)
        let isQueued = model.isQueued(item.id)
        return VStack(spacing: 8) {
            if item.info.isBurst || item.info.isScreenCapture || item.info.isPanorama {
                FactPills(model: model, item: item)
            }
            MediaBar(media: state.media)
            HStack {
                ShareButton(items: { [item] }) { icon("square.and.arrow.up") }
                Spacer()
                Button { model.setFavourite(!isFavourite, for: [item]) } label: {
                    icon(isFavourite ? "heart.fill" : "heart").foregroundColor(isFavourite ? .pink : .white)
                }
                .accessibilityLabel(isFavourite ? "Remove from favourites" : "Favourite")
                .accessibilityIdentifier("viewerFavourite")
                Spacer()
                Button { showsInfo = true } label: { icon("info.circle") }
                    .accessibilityLabel("Info")
                    .accessibilityIdentifier("info")
                Spacer()
                if item.info.kind == .video {
                    Button { showsShrink = true } label: { icon("arrow.down.right.and.arrow.up.left") }
                        .accessibilityLabel("Make smaller")
                        .accessibilityIdentifier("shrink")
                    Spacer()
                }
                Button {
                    Haptics.tick()
                    model.setQueued(!isQueued, for: [item])
                } label: {
                    Label(isQueued ? "In chute" : "Chute", systemImage: isQueued ? "tray.full.fill" : "tray.and.arrow.down.fill")
                        .font(.subheadline.weight(.semibold))
                        .foregroundColor(isQueued ? .canvas : .queued)
                        .padding(.horizontal, 16)
                        .frame(minHeight: 44)
                        .background(isQueued ? Color.queued : Color.white.opacity(0.14), in: Capsule())
                }
                .accessibilityHint(isQueued ? "Takes it out of the chute" : "Puts it in the chute")
                .accessibilityIdentifier("viewerChute")
            }
        }
        .padding(.horizontal, 16)
        .padding(.top, 32)
        .padding(.bottom, 8)
        .background {
            LinearGradient(colors: [.clear, .black.opacity(0.8)], startPoint: .top, endPoint: .bottom)
                .ignoresSafeArea()
                .allowsHitTesting(false)
        }
    }

    private func icon(_ name: String) -> some View {
        Image(systemName: name).font(.title3).frame(width: 44, height: 44).contentShape(Rectangle())
    }
}

// MARK: Pages

/// Makes a page only when it is needed, so the number of photos doesn't matter.
private struct Pager: UIViewControllerRepresentable {
    let model: GalleryModel
    let state: ViewerState

    func makeCoordinator() -> Coordinator { Coordinator(model: model, state: state) }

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
        state.showPage = { [weak pager, weak coordinator] index in
            guard let pager, let coordinator, let page = coordinator.page(index) else { return }
            pager.setViewControllers([page], direction: .forward, animated: false)
            coordinator.play(page)
        }
        if state.needsOwnDrag { coordinator.addDrag(to: pager) }
        return pager
    }

    func updateUIViewController(_ pager: UIPageViewController, context: Context) {}

    @MainActor
    final class Coordinator: NSObject, UIPageViewControllerDataSource, UIPageViewControllerDelegate,
        UIGestureRecognizerDelegate {
        let model: GalleryModel
        let state: ViewerState
        private weak var pager: UIPageViewController?

        init(model: GalleryModel, state: ViewerState) {
            self.model = model
            self.state = state
        }

        func page(_ index: Int) -> PageController? {
            guard state.ids.indices.contains(index), let item = model.item(state.ids[index]) else { return nil }
            let page = PageController(item: item, index: index)
            page.onTap = { [weak state] in state?.showsControls.toggle() }
            return page
        }

        func play(_ page: PageController) { state.media.show(page.item, in: page.mediaHost) }

        func pageViewController(
            _ pager: UIPageViewController, viewControllerBefore controller: UIViewController
        ) -> UIViewController? { (controller as? PageController).flatMap { page($0.index - 1) } }

        func pageViewController(
            _ pager: UIPageViewController, viewControllerAfter controller: UIViewController
        ) -> UIViewController? { (controller as? PageController).flatMap { page($0.index + 1) } }

        func pageViewController(
            _ pager: UIPageViewController, didFinishAnimating finished: Bool,
            previousViewControllers: [UIViewController], transitionCompleted: Bool
        ) {
            guard transitionCompleted, let page = pager.viewControllers?.first as? PageController else { return }
            state.index = page.index
            play(page)
        }

        // MARK: Drag down to close, where iOS doesn't provide it

        func addDrag(to pager: UIPageViewController) {
            self.pager = pager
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
    private var requests: [PHImageRequestID] = []
    private var bestWidth: CGFloat = 0
    private var isSharp = false

    init(item: Item, index: Int) {
        self.item = item
        self.index = index
        zoom = ZoomScrollView(aspect: CGSize(width: max(1, item.asset.pixelWidth), height: max(1, item.asset.pixelHeight)))
        super.init(nibName: nil, bundle: nil)
    }

    required init?(coder: NSCoder) { fatalError("Not used from a storyboard") }

    override func loadView() { view = zoom }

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
        requests.forEach { PHImageManager.default().cancelImageRequest($0) }
        requests = []
        zoom.setZoomScale(1, animated: false)
        if isSharp {
            isSharp = false
            bestWidth = 0
            zoom.imageView.image = nil
        }
    }

    private func request(side: CGFloat) {
        let options = PHImageRequestOptions()
        options.isNetworkAccessAllowed = true
        requests.append(PHImageManager.default().requestImage(
            for: item.asset, targetSize: CGSize(width: side, height: side), contentMode: .aspectFit, options: options
        ) { [weak self] image, _ in
            // A late small image must not replace a sharp one.
            guard let self, let image, image.size.width * image.scale >= self.bestWidth else { return }
            self.bestWidth = image.size.width * image.scale
            self.zoom.imageView.image = image
        })
    }
}

private final class ZoomScrollView: UIScrollView, UIScrollViewDelegate {
    let imageView = UIImageView()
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

private struct InfoView: View {
    let item: Item
    @State private var name: String?
    @State private var bytes: Int64?
    @Environment(\.dismiss) private var dismiss

    private struct Place: Identifiable {
        let id = 0
        let coordinate: CLLocationCoordinate2D
    }

    var body: some View {
        NavigationStack {
            List {
                Section {
                    row("Date", item.day)
                    if let time = item.time { row("Time", time) }
                    if let name { row("Name", name) }
                    row("Dimensions", "\(item.asset.pixelWidth) × \(item.asset.pixelHeight)")
                    if item.info.kind == .video { row("Length", durationText(item.info.duration)) }
                    if let bytes { row("Size", "About \(sizeText(bytes))") }
                }
                .listRowBackground(Color.surface)
                if let coordinate = item.asset.location?.coordinate {
                    Section("Place") {
                        Map(
                            coordinateRegion: .constant(MKCoordinateRegion(
                                center: coordinate, latitudinalMeters: 2000, longitudinalMeters: 2000)),
                            annotationItems: [Place(coordinate: coordinate)]
                        ) { MapMarker(coordinate: $0.coordinate, tint: .orange) }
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
        .presentationDetents([.medium, .large])
        .task {
            let asset = item.asset
            name = await Task.detached {
                PHAssetResource.assetResources(for: asset).first { $0.type == .photo || $0.type == .video }?.originalFilename
            }.value
            bytes = await SizeIndex.shared.sizes(of: [asset])[item.id]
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
