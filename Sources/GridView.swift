import Photos
import SwiftUI

/// The photo grid, for any number of items. UIKit reuses its cells, so it stays smooth and small.
struct GridView: UIViewControllerRepresentable {
    let model: GalleryModel
    let items: [Item]
    /// Another one whenever the items change.
    let version: UUID
    let hasMonths: Bool
    var topSpace: CGFloat = 0
    var bottomSpace: CGFloat = 0
    /// Another one whenever more is known about the videos.
    var videoVersion = 0
    @Binding var isSelecting: Bool
    @Binding var selected: Set<String>
    let scope: Scope
    var part = MediaFilter.all
    /// The item to scroll to and outline.
    var focus: String?
    /// Replaces opening the item.
    var onPick: ((Item) -> Void)?

    func makeUIViewController(context: Context) -> GridController { GridController(model: model) }

    func updateUIViewController(_ grid: GridController, context: Context) {
        grid.scope = scope
        grid.part = part
        grid.focus = focus
        grid.topSpace = topSpace
        grid.onPick = onPick
        grid.bottomSpace = bottomSpace
        grid.onSelect = { selected = $0 }
        grid.show(items, version: version, hasMonths: hasMonths)
        grid.setSelecting(isSelecting)
        grid.setSelected(selected)
        grid.reveal(model.lastExit)
    }
}

final class GridController: UICollectionViewController, UICollectionViewDataSourcePrefetching {
    var scope = Scope.all
    var part = MediaFilter.all
    var focus: String?
    var onPick: ((Item) -> Void)?
    private var hasFocused = false
    private let pinch = UIPinchGestureRecognizer()
    /// Two fingers always mean zooming, also before the pinch has moved far enough to count.
    private var isPinching: Bool { pinch.numberOfTouches > 1 }
    var onSelect: (Set<String>) -> Void = { _ in }
    var topSpace: CGFloat = 0 {
        didSet {
            guard topSpace != oldValue else { return }
            let isAtTop = collectionView.contentOffset.y <= 1 - collectionView.adjustedContentInset.top
            collectionView.contentInset.top = topSpace
            if isAtTop { collectionView.contentOffset.y = -collectionView.adjustedContentInset.top }
        }
    }
    var bottomSpace: CGFloat = 0 {
        didSet { if bottomSpace != oldValue { collectionView.contentInset.bottom = bottomSpace } }
    }

    private struct Section {
        let month: Month?
        let range: Range<Int>
    }

    private static let steps = [2, 3, 5, 7]
    private static let columnsKey = "gridColumns"

    private let model: GalleryModel
    private var items: [Item] = []
    private var indexByID: [String: Int] = [:]
    private var version: UUID?
    private var sections: [Section] = []
    private var pixels = CGSize.zero
    private var laidOutWidth: CGFloat = 0
    private var columns = UserDefaults.standard.object(forKey: columnsKey) as? Int ?? 3
    private var layout: UICollectionViewFlowLayout { collectionViewLayout as! UICollectionViewFlowLayout }

    init(model: GalleryModel) {
        self.model = model
        seenExit = model.lastExit?.token
        super.init(collectionViewLayout: UICollectionViewFlowLayout())
    }

    required init?(coder: NSCoder) { fatalError("Not used from a storyboard") }

    override func viewDidLoad() {
        super.viewDidLoad()
        layout.minimumInteritemSpacing = 2
        layout.minimumLineSpacing = 2
        layout.estimatedItemSize = .zero
        layout.sectionHeadersPinToVisibleBounds = true
        collectionView.backgroundColor = .canvas
        collectionView.alwaysBounceVertical = true
        collectionView.allowsMultipleSelectionDuringEditing = true
        collectionView.prefetchDataSource = self
        collectionView.register(GridCell.self, forCellWithReuseIdentifier: "cell")
        collectionView.register(
            GridHeader.self, forSupplementaryViewOfKind: UICollectionView.elementKindSectionHeader,
            withReuseIdentifier: "header")
        let scrub = UIPanGestureRecognizer(target: self, action: #selector(scrubbed))
        scrubber.addGestureRecognizer(scrub)
        collectionView.panGestureRecognizer.require(toFail: scrub)
        collectionView.addSubview(scrubber)
        pinch.addTarget(self, action: #selector(pinched))
        collectionView.addGestureRecognizer(pinch)
    }

    override func viewDidLayoutSubviews() {
        super.viewDidLayoutSubviews()
        if collectionView.bounds.width != laidOutWidth {
            laidOutWidth = collectionView.bounds.width
            resizeCells()
        }
        if !hasFocused, let focus, let path = path(of: focus) {
            hasFocused = true
            collectionView.layoutIfNeeded()
            collectionView.scrollToItem(at: path, at: .centeredVertically, animated: false)
        }
    }

    private func resizeCells() {
        guard laidOutWidth > 0 else { return }
        let side = floor((laidOutWidth - 2 * CGFloat(columns - 1)) / CGFloat(columns))
        layout.itemSize = CGSize(width: side, height: side)
        let scale = traitCollection.displayScale
        pixels = CGSize(width: side * scale, height: side * scale)
        Thumbnails.manager.stopCachingImagesForAllAssets()
    }

    // MARK: Contents

    func show(_ new: [Item], version: UUID, hasMonths: Bool) {
        // A new heart or decision only needs the marks redrawn.
        if version == self.version { return refreshMarks() }
        self.version = version
        let isSame = new.count == items.count && zip(new, items).allSatisfy { $0.id == $1.id }
        items = new
        if isSame { return refreshMarks() }
        indexByID = Dictionary(new.enumerated().map { ($1.id, $0) }, uniquingKeysWith: { first, _ in first })
        let chosen = selectedIDs
        sections = []
        if hasMonths {
            var start = 0
            for index in new.indices where index + 1 == new.count || new[index + 1].info.month != new[index].info.month {
                sections.append(Section(month: new[index].info.month, range: start..<index + 1))
                start = index + 1
            }
        } else if !new.isEmpty {
            sections = [Section(month: nil, range: 0..<new.count)]
        }
        layout.headerReferenceSize = CGSize(width: 0, height: hasMonths ? 48 : 0)
        // The handle takes its place there.
        collectionView.showsVerticalScrollIndicator = !hasMonths
        collectionView.reloadData()
        select(chosen)
    }

    private func refreshMarks() {
        for path in collectionView.indexPathsForVisibleItems {
            guard let item = item(at: path), let cell = collectionView.cellForItem(at: path) as? GridCell else { continue }
            // An edited photo looks different now.
            if cell.isOutdated(item) { cell.load(item, pixels: pixels) }
            mark(cell, item)
        }
    }

    private func mark(_ cell: GridCell?, _ item: Item) {
        let isSmall = columns > 5
        var note: String?
        if scope == .largest {
            note = model.sizes[item.id].map(sizeText)
        } else if scope == .category(.videos), let bytes = model.videos.bytes(of: item) {
            note = columns > 3 ? sizeText(bytes) : "\(durationText(item.info.duration))  \(sizeText(bytes))"
        } else if item.info.kind == .video {
            note = durationText(item.info.duration)
        }
        let state = scope.isAboutSize ? model.videos.state(of: item) : nil
        cell?.mark(
            note: isSmall ? nil : note, badge: isSmall ? nil : state?.badge(for: item.asset),
            isMade: state?.kind == .made, about: state?.text(for: item.asset), isFavourite: model.isFavourite(item) && !isSmall,
            isQueued: model.isQueued(item.id), hasRoom: !isSmall || !isEditing, isCurrent: item.id == focus)
    }

    private func item(at path: IndexPath) -> Item? {
        guard sections.indices.contains(path.section) else { return nil }
        let index = sections[path.section].range.lowerBound + path.item
        return items.indices.contains(index) ? items[index] : nil
    }

    private func path(of id: String) -> IndexPath? {
        guard let index = indexByID[id],
              let section = sections.firstIndex(where: { $0.range.contains(index) }) else { return nil }
        return IndexPath(item: index - sections[section].range.lowerBound, section: section)
    }

    override func numberOfSections(in view: UICollectionView) -> Int { sections.count }

    override func collectionView(_ view: UICollectionView, numberOfItemsInSection section: Int) -> Int {
        sections[section].range.count
    }

    override func collectionView(_ view: UICollectionView, cellForItemAt path: IndexPath) -> UICollectionViewCell {
        let cell = view.dequeueReusableCell(withReuseIdentifier: "cell", for: path) as! GridCell
        if let item = item(at: path) {
            cell.load(item, pixels: pixels)
            mark(cell, item)
        }
        return cell
    }

    override func collectionView(
        _ view: UICollectionView, viewForSupplementaryElementOfKind kind: String, at path: IndexPath
    ) -> UICollectionReusableView {
        let header = view.dequeueReusableSupplementaryView(ofKind: kind, withReuseIdentifier: "header", for: path)
        let section = sections[path.section]
        (header as? GridHeader)?.set(section.month?.title ?? "", count: section.range.count)
        return header
    }

    /// Without this, the cache would hold on to every tile that was ever shown.
    override func collectionView(
        _ view: UICollectionView, didEndDisplaying cell: UICollectionViewCell, forItemAt path: IndexPath
    ) {
        guard let item = item(at: path) else { return }
        Thumbnails.manager.stopCachingImages(
            for: [item.asset], targetSize: pixels, contentMode: .aspectFill, options: Thumbnails.options)
    }

    func collectionView(_ view: UICollectionView, prefetchItemsAt paths: [IndexPath]) {
        // Racing through years with the handle, nothing ahead stays long enough to be worth loading.
        guard !scrubber.isActive else { return }
        Thumbnails.manager.startCachingImages(
            for: paths.compactMap { item(at: $0)?.asset }, targetSize: pixels, contentMode: .aspectFill,
            options: Thumbnails.options)
    }

    func collectionView(_ view: UICollectionView, cancelPrefetchingForItemsAt paths: [IndexPath]) {
        Thumbnails.manager.stopCachingImages(
            for: paths.compactMap { item(at: $0)?.asset }, targetSize: pixels, contentMode: .aspectFill,
            options: Thumbnails.options)
    }

    // MARK: Scroll handle

    private let scrubber = Scrubber()
    private var hideTask: Task<Void, Never>?

    /// How far the handle and the content can move.
    private var track: (handle: CGFloat, start: CGFloat, content: CGFloat) {
        let insets = collectionView.adjustedContentInset
        let visible = collectionView.bounds.height - insets.top - insets.bottom
        return (visible - Scrubber.height, -insets.top,
                collectionView.contentSize.height + insets.top + insets.bottom - collectionView.bounds.height)
    }

    override func scrollViewDidScroll(_ scrollView: UIScrollView) {
        // Only where scrolling takes long, and where a month says something about the place.
        guard sections.count > 1, track.content > scrollView.bounds.height / 2, track.handle > 0 else {
            scrubber.alpha = 0
            return
        }
        let offset = scrollView.contentOffset.y
        let share = max(0, min(1, (offset - track.start) / track.content))
        scrubber.frame = CGRect(
            x: scrollView.bounds.width - Scrubber.width, y: offset - track.start + share * track.handle,
            width: Scrubber.width, height: Scrubber.height)
        if scrollView.isTracking || scrollView.isDecelerating || scrubber.isActive { showScrubber() }
    }

    private func showScrubber() {
        scrubber.alpha = 1
        // Touches follow the order of the views, and new cells are added on top.
        collectionView.bringSubviewToFront(scrubber)
        hideTask?.cancel()
        hideTask = Task { [weak self] in
            // Long enough to reach over with the thumb.
            try? await Task.sleep(nanoseconds: 2_500_000_000)
            guard !Task.isCancelled, let self, !self.scrubber.isActive else { return }
            UIView.animate(withDuration: 0.3) { self.scrubber.alpha = 0 }
        }
    }

    @objc private func scrubbed(_ pan: UIPanGestureRecognizer) {
        switch pan.state {
        case .began, .changed:
            if pan.state == .began {
                collectionView.setContentOffset(collectionView.contentOffset, animated: false)
                scrubber.isActive = true
            }
            guard track.handle > 0 else { return }
            let moved = pan.translation(in: view.window).y / track.handle * track.content
            pan.setTranslation(.zero, in: view.window)
            collectionView.contentOffset.y = max(
                track.start, min(track.start + track.content, collectionView.contentOffset.y + moved))
            if let month = collectionView.indexPathsForVisibleItems.min().flatMap({ sections[$0.section].month }) {
                if let old = scrubber.month, old.year != month.year { Haptics.tick() }
                scrubber.month = month
            }
        default:
            scrubber.isActive = false
            scrubber.month = nil
            showScrubber()
        }
    }

    // MARK: Density

    @objc private func pinched() {
        guard pinch.state == .changed, let index = Self.steps.firstIndex(of: columns) else { return }
        let next = pinch.scale > 1.3 ? index - 1 : pinch.scale < 0.75 ? index + 1 : index
        guard next != index, Self.steps.indices.contains(next) else { return }
        pinch.scale = 1
        // Keeps the photo under the fingers in view.
        let anchor = collectionView.indexPathForItem(at: pinch.location(in: collectionView))
        columns = Self.steps[next]
        UserDefaults.standard.set(columns, forKey: Self.columnsKey)
        Haptics.tick()
        UIView.animate(withDuration: 0.3, delay: 0, usingSpringWithDamping: 0.9, initialSpringVelocity: 0) {
            self.resizeCells()
            self.collectionView.layoutIfNeeded()
            if let anchor { self.collectionView.scrollToItem(at: anchor, at: .centeredVertically, animated: false) }
        }
        // Sharper or lighter images for the new size.
        let chosen = selectedIDs
        collectionView.reloadItems(at: collectionView.indexPathsForVisibleItems)
        select(chosen)
    }

    // MARK: Opening and selecting

    override func collectionView(_ view: UICollectionView, didSelectItemAt path: IndexPath) {
        if isEditing { return changeSelection(path, isOn: true) }
        view.deselectItem(at: path, animated: false)
        guard let item = item(at: path) else { return }
        if let onPick { return onPick(item) }
        // The same screen as when reviewing, so an item looks and works the same everywhere.
        model.review(scope, part: part, ids: items.map(\.id), from: item.id)
    }

    override func collectionView(_ view: UICollectionView, didDeselectItemAt path: IndexPath) {
        if isEditing { changeSelection(path, isOn: false) }
    }

    override func collectionView(
        _ view: UICollectionView, shouldBeginMultipleSelectionInteractionAt path: IndexPath
    ) -> Bool {
        // Outside of selecting, iOS would start it with a two-finger drag, which is how a pinch begins.
        isEditing && !isPinching
    }

    override func collectionView(_ view: UICollectionView, shouldSelectItemAt path: IndexPath) -> Bool { !isPinching }

    override func collectionView(_ view: UICollectionView, shouldDeselectItemAt path: IndexPath) -> Bool { !isPinching }

    /// Kept up to date by every tap, because reloading the grid clears its own selection.
    private var selectedIDs: Set<String> = []

    /// One at a time, because sliding over tiles calls this for each of them.
    private func changeSelection(_ path: IndexPath, isOn: Bool) {
        guard let item = item(at: path) else { return }
        if isOn { selectedIDs.insert(item.id) } else { selectedIDs.remove(item.id) }
        onSelect(selectedIDs)
    }

    /// For changes from outside, such as selecting everything.
    func setSelected(_ ids: Set<String>) {
        guard isEditing, ids != selectedIDs else { return }
        for id in selectedIDs.subtracting(ids) {
            if let path = path(of: id) { collectionView.deselectItem(at: path, animated: false) }
        }
        let new = ids.subtracting(selectedIDs)
        selectedIDs = ids
        select(new)
    }

    private func select(_ ids: Set<String>) {
        guard isEditing, !ids.isEmpty else { return }
        for id in ids {
            if let path = path(of: id) { collectionView.selectItem(at: path, animated: false, scrollPosition: []) }
        }
    }

    func setSelecting(_ isSelecting: Bool) {
        guard isEditing != isSelecting else { return }
        isEditing = isSelecting
        collectionView.isEditing = isSelecting
        refreshMarks()
        if !isSelecting {
            selectedIDs = []
            for path in collectionView.indexPathsForSelectedItems ?? [] {
                collectionView.deselectItem(at: path, animated: false)
            }
        }
    }

    private var seenExit: UUID?

    /// After the deck closes, the place it ended on is in view.
    func reveal(_ exit: GalleryModel.DeckExit?) {
        guard let exit, exit.token != seenExit else { return }
        seenExit = exit.token
        guard exit.scope == scope, let path = path(of: exit.id) else { return }
        collectionView.layoutIfNeeded()
        if !collectionView.indexPathsForVisibleItems.contains(path) {
            collectionView.scrollToItem(at: path, at: .centeredVertically, animated: false)
        }
    }

    // MARK: Long press

    override func collectionView(
        _ view: UICollectionView, contextMenuConfigurationForItemsAt paths: [IndexPath], point: CGPoint
    ) -> UIContextMenuConfiguration? {
        guard !isEditing, !isPinching, onPick == nil, let path = paths.first, let item = item(at: path) else { return nil }
        let isFavourite = model.isFavourite(item)
        let isQueued = model.isQueued(item.id)
        let model = self.model
        let scope = self.scope
        return UIContextMenuConfiguration(identifier: nil, previewProvider: nil) { _ in
            var actions = [
                UIAction(title: "Share", image: UIImage(systemName: "square.and.arrow.up")) { _ in
                    Task { await share([item]) }
                },
                UIAction(
                    title: isFavourite ? "Unfavourite" : "Favourite",
                    image: UIImage(systemName: isFavourite ? "heart.slash" : "heart")
                ) { _ in model.setFavourite(!isFavourite, for: [item]) },
                UIAction(
                    title: isQueued ? "Take out of Trash" : "Move to Trash",
                    image: UIImage(systemName: isQueued ? "trash.slash" : "trash")
                ) { _ in
                    if isQueued { Task { await model.putBack([item]) } } else { model.setQueued(true, for: [item]) }
                },
            ]
            let isPair = model.pair(item.id) != nil
            if item.info.kind != .photo || isPair {
                let isVideo = item.info.kind == .video
                actions.insert(UIAction(
                    title: isPair ? "Original and Copy" : isVideo ? "Make Smaller" : "Keep Only the Photo",
                    image: UIImage(systemName: isPair ? "rectangle.on.rectangle" : isVideo ? "arrow.down.right.and.arrow.up.left" : "livephoto.slash")
                ) { _ in ShrinkView.open(item, model: model) }, at: 1)
            }
            if !model.isLimited {
                actions.insert(UIAction(
                    title: "Add to Album", image: UIImage(systemName: "rectangle.stack.badge.plus")
                ) { _ in
                    Presenter.front?.present(
                        UIHostingController(rootView: AlbumPicker(items: [item], model: model)), animated: true)
                }, at: 1)
            }
            if scope == .all {
                actions.insert(UIAction(
                    title: "Review \(item.info.month.title)", image: UIImage(systemName: "hand.draw")
                ) { _ in model.review(.month(item.info.month)) }, at: 0)
            }
            return UIMenu(children: actions)
        }
    }
}

/// A handle at the right edge, with the month beside it while it is held.
final class Scrubber: UIView {
    static let width: CGFloat = 44
    static let height: CGFloat = 60

    var isActive = false
    var month: Month? {
        didSet {
            bubble.isHidden = month == nil
            bubble.text = month?.title
            setNeedsLayout()
        }
    }

    private let handle = UIView()
    private let bubble = UILabel()

    init() {
        super.init(frame: .zero)
        alpha = 0
        layer.zPosition = 1000
        handle.backgroundColor = UIColor(white: 1, alpha: 0.85)
        handle.layer.cornerRadius = 3
        bubble.font = .rounded(17, .semibold)
        bubble.textColor = .canvas
        bubble.backgroundColor = .white
        bubble.textAlignment = .center
        bubble.clipsToBounds = true
        bubble.isHidden = true
        addSubview(handle)
        addSubview(bubble)
        accessibilityIdentifier = "scrubber"
    }

    required init?(coder: NSCoder) { fatalError("Not used from a storyboard") }

    override func layoutSubviews() {
        super.layoutSubviews()
        handle.frame = CGRect(x: bounds.width - 12, y: 4, width: 6, height: bounds.height - 8)
        let size = CGSize(width: bubble.intrinsicContentSize.width + 32, height: 44)
        bubble.frame = CGRect(x: -size.width - 8, y: (bounds.height - size.height) / 2, width: size.width, height: size.height)
        bubble.layer.cornerRadius = size.height / 2
    }
}

final class GridHeader: UICollectionReusableView {
    private let label = UILabel()

    override init(frame: CGRect) {
        super.init(frame: frame)
        backgroundColor = UIColor.canvas.withAlphaComponent(0.92)
        label.frame = bounds.insetBy(dx: 16, dy: 0)
        label.autoresizingMask = [.flexibleWidth, .flexibleHeight]
        addSubview(label)
        label.accessibilityTraits = .header
    }

    required init?(coder: NSCoder) { fatalError("Not used from a storyboard") }

    func set(_ title: String, count: Int) {
        let text = NSMutableAttributedString(string: title, attributes: [
            .font: UIFont.rounded(17, .semibold), .foregroundColor: UIColor.white,
        ])
        text.append(NSAttributedString(string: "   \(count.formatted())", attributes: [
            .font: UIFont.rounded(15, .regular), .foregroundColor: UIColor(white: 0.65, alpha: 1),
        ]))
        label.attributedText = text
    }
}

final class GridCell: UICollectionViewCell {
    private let imageView = UIImageView()
    private let shade = CAGradientLayer()
    private let duration = UILabel()
    private let badge = UILabel()
    /// Behind the badge, which has to be readable on any picture.
    private let pill = UIView()
    private let heart = UIImageView(image: UIImage(systemName: "heart.fill"))
    private let queued = UIImageView(image: UIImage(systemName: "trash.fill"))
    private let check = UIImageView()
    private var id: String?
    private var modified: Date?
    private var isCurrent = false
    private var request: PictureRequest?

    override init(frame: CGRect) {
        super.init(frame: frame)
        contentView.backgroundColor = UIColor(white: 0.13, alpha: 1)
        contentView.clipsToBounds = true
        imageView.contentMode = .scaleAspectFill
        imageView.clipsToBounds = true
        contentView.addSubview(imageView)
        shade.colors = [UIColor.clear.cgColor, UIColor(white: 0, alpha: 0.85).cgColor]
        contentView.layer.addSublayer(shade)
        duration.font = .monospacedDigitSystemFont(ofSize: 12, weight: .semibold)
        duration.textColor = .white
        duration.textAlignment = .right
        badge.font = .monospacedDigitSystemFont(ofSize: 11, weight: .semibold)
        badge.adjustsFontSizeToFitWidth = true
        badge.minimumScaleFactor = 0.7
        pill.backgroundColor = UIColor(white: 0, alpha: 0.72)
        pill.layer.cornerRadius = 9
        heart.tintColor = .white
        queued.tintColor = .white
        queued.backgroundColor = UIColor(Color.deletion)
        queued.contentMode = .center
        queued.preferredSymbolConfiguration = UIImage.SymbolConfiguration(pointSize: 11, weight: .semibold)
        queued.clipsToBounds = true
        for view in [duration, pill, badge, heart, queued, check] { contentView.addSubview(view) }
        isAccessibilityElement = true
        accessibilityIdentifier = "gridItem"
    }

    required init?(coder: NSCoder) { fatalError("Not used from a storyboard") }

    override func layoutSubviews() {
        super.layoutSubviews()
        let size = contentView.bounds.size
        imageView.frame = contentView.bounds
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        shade.frame = CGRect(x: 0, y: size.height - 32, width: size.width, height: 32)
        CATransaction.commit()
        duration.frame = CGRect(x: 24, y: size.height - 22, width: size.width - 30, height: 18)
        pill.frame = CGRect(x: 4, y: size.height - 42, width: min(badge.intrinsicContentSize.width + 12, size.width - 8), height: 18)
        badge.frame = pill.frame.insetBy(dx: 6, dy: 0)
        heart.frame = CGRect(x: 6, y: size.height - 20, width: 15, height: 14)
        queued.frame = CGRect(x: size.width - 30, y: 6, width: 24, height: 24)
        queued.layer.cornerRadius = 12
        check.frame = CGRect(x: 6, y: 6, width: 24, height: 24)
    }

    func isOutdated(_ item: Item) -> Bool { id == item.id && modified != item.asset.modificationDate }

    func load(_ item: Item, pixels: CGSize) {
        cancel()
        id = item.id
        modified = item.asset.modificationDate
        accessibilityLabel = item.spoken
        request = PictureRequest(
            item.asset, size: pixels, mode: .aspectFill, options: Thumbnails.options, manager: Thumbnails.manager
        ) { [weak self] image, _ in
            // The cell may show another photo by now.
            guard let self, self.id == item.id, let image else { return }
            self.imageView.image = image
        }
        request?.start()
    }

    func mark(note: String?, badge text: String?, isMade: Bool, about: String?, isFavourite: Bool, isQueued: Bool, hasRoom: Bool, isCurrent: Bool) {
        self.isCurrent = isCurrent
        setNeedsUpdateConfiguration()
        duration.text = note
        if badge.text != text { setNeedsLayout() }
        badge.text = text
        badge.textColor = isMade ? UIColor(Color.kept) : .white
        pill.isHidden = text == nil
        heart.isHidden = !isFavourite
        // Beside the circle for selecting, small tiles only have room for the dimming.
        queued.isHidden = !isQueued || !hasRoom
        imageView.alpha = isQueued ? 0.45 : 1
        shade.isHidden = duration.text == nil && heart.isHidden
        accessibilityValue = [about, isFavourite ? "favourite" : nil, isQueued ? "in the trash" : nil]
            .compactMap { $0 }.joined(separator: ", ")
    }

    override func updateConfiguration(using state: UICellConfigurationState) {
        super.updateConfiguration(using: state)
        check.isHidden = !state.isEditing
        check.image = UIImage(systemName: state.isSelected ? "checkmark.circle.fill" : "circle")
        check.tintColor = state.isSelected ? .systemBlue : .white
        let isChosen = state.isEditing && state.isSelected
        contentView.layer.borderWidth = isChosen || isCurrent ? 3 : 0
        contentView.layer.borderColor = (isChosen ? UIColor.systemBlue : .white).cgColor
    }

    override func prepareForReuse() {
        super.prepareForReuse()
        cancel()
        imageView.image = nil
    }

    private func cancel() {
        request?.cancel()
        request = nil
        id = nil
    }
}
