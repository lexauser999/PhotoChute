import Photos
import SwiftUI

/// The photo grid, for any number of items. UIKit reuses its cells, so it stays smooth and small.
struct GridView: UIViewControllerRepresentable {
    let model: GalleryModel
    let items: [Item]
    let hasMonths: Bool
    var bottomSpace: CGFloat = 0
    @Binding var isSelecting: Bool
    @Binding var selected: Set<String>
    let scope: Scope
    /// The item to scroll to and outline.
    var focus: String?
    /// Replaces opening the viewer.
    var onPick: ((Item) -> Void)?

    func makeUIViewController(context: Context) -> GridController { GridController(model: model) }

    func updateUIViewController(_ grid: GridController, context: Context) {
        grid.scope = scope
        grid.focus = focus
        grid.onPick = onPick
        grid.bottomSpace = bottomSpace
        grid.onSelect = { selected = $0 }
        grid.onStartSelecting = { isSelecting = true }
        grid.show(items, hasMonths: hasMonths)
        grid.setSelecting(isSelecting)
    }
}

final class GridController: UICollectionViewController, UICollectionViewDataSourcePrefetching {
    var scope = Scope.all
    var focus: String?
    var onPick: ((Item) -> Void)?
    private var hasFocused = false
    var onSelect: (Set<String>) -> Void = { _ in }
    var onStartSelecting: () -> Void = {}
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
    private var sections: [Section] = []
    private var pixels = CGSize.zero
    private var laidOutWidth: CGFloat = 0
    private var columns = UserDefaults.standard.object(forKey: columnsKey) as? Int ?? 3
    private var layout: UICollectionViewFlowLayout { collectionViewLayout as! UICollectionViewFlowLayout }

    init(model: GalleryModel) {
        self.model = model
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
        collectionView.addGestureRecognizer(UIPinchGestureRecognizer(target: self, action: #selector(pinched)))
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

    func show(_ new: [Item], hasMonths: Bool) {
        // The same photos with a new heart or decision only need their marks redrawn.
        let isSame = new.count == items.count && zip(new, items).allSatisfy { $0.id == $1.id }
        items = new
        if isSame { return refreshMarks() }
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
        collectionView.reloadData()
        select(chosen)
    }

    private func refreshMarks() {
        for path in collectionView.indexPathsForVisibleItems {
            if let item = item(at: path) { mark(collectionView.cellForItem(at: path) as? GridCell, item) }
        }
    }

    private func mark(_ cell: GridCell?, _ item: Item) {
        let isSmall = columns > 5
        var note: String?
        if scope == .largest {
            note = model.sizes[item.id].map(sizeText)
        } else if item.info.kind == .video {
            note = durationText(item.info.duration)
        }
        cell?.mark(
            note: isSmall ? nil : note, isFavourite: model.isFavourite(item) && !isSmall,
            isQueued: model.isQueued(item.id), isCurrent: item.id == focus)
    }

    private func item(at path: IndexPath) -> Item? {
        guard sections.indices.contains(path.section) else { return nil }
        let index = sections[path.section].range.lowerBound + path.item
        return items.indices.contains(index) ? items[index] : nil
    }

    private func path(of id: String) -> IndexPath? {
        guard let index = items.firstIndex(where: { $0.id == id }),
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

    func collectionView(_ view: UICollectionView, prefetchItemsAt paths: [IndexPath]) {
        Thumbnails.manager.startCachingImages(
            for: paths.compactMap { item(at: $0)?.asset }, targetSize: pixels, contentMode: .aspectFill,
            options: Thumbnails.options)
    }

    func collectionView(_ view: UICollectionView, cancelPrefetchingForItemsAt paths: [IndexPath]) {
        Thumbnails.manager.stopCachingImages(
            for: paths.compactMap { item(at: $0)?.asset }, targetSize: pixels, contentMode: .aspectFill,
            options: Thumbnails.options)
    }

    // MARK: Density

    @objc private func pinched(_ pinch: UIPinchGestureRecognizer) {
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
        if isEditing { return reportSelection() }
        view.deselectItem(at: path, animated: false)
        guard let item = item(at: path) else { return }
        if let onPick { return onPick(item) }
        Viewer.open(items.map(\.id), at: item.id, model: model, source: { [weak self] id in self?.tile(for: id) })
    }

    override func collectionView(_ view: UICollectionView, didDeselectItemAt path: IndexPath) {
        if isEditing { reportSelection() }
    }

    override func collectionView(
        _ view: UICollectionView, shouldBeginMultipleSelectionInteractionAt path: IndexPath
    ) -> Bool { true }

    override func collectionView(
        _ view: UICollectionView, didBeginMultipleSelectionInteractionAt path: IndexPath
    ) {
        if !isEditing {
            setSelecting(true)
            onStartSelecting()
        }
    }

    /// Kept up to date by every tap, because reloading the grid clears its own selection.
    private var selectedIDs: Set<String> = []

    private func reportSelection() {
        selectedIDs = Set((collectionView.indexPathsForSelectedItems ?? []).compactMap { item(at: $0)?.id })
        onSelect(selectedIDs)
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
        if !isSelecting {
            selectedIDs = []
            for path in collectionView.indexPathsForSelectedItems ?? [] {
                collectionView.deselectItem(at: path, animated: false)
            }
        }
    }

    /// Scrolls to the photo the viewer ended on, so it can shrink back into its own place.
    private func tile(for id: String) -> UIView? {
        guard let path = path(of: id) else { return nil }
        if !collectionView.indexPathsForVisibleItems.contains(path) {
            collectionView.scrollToItem(at: path, at: .centeredVertically, animated: false)
            collectionView.layoutIfNeeded()
        }
        return collectionView.cellForItem(at: path)
    }

    // MARK: Long press

    override func collectionView(
        _ view: UICollectionView, contextMenuConfigurationForItemsAt paths: [IndexPath], point: CGPoint
    ) -> UIContextMenuConfiguration? {
        guard !isEditing, onPick == nil, let path = paths.first, let item = item(at: path) else { return nil }
        let isFavourite = model.isFavourite(item)
        let isQueued = model.isQueued(item.id)
        let model = self.model
        let scope = self.scope
        return UIContextMenuConfiguration(identifier: nil, previewProvider: nil) { _ in
            UIMenu(children: [
                UIAction(title: "Review from Here", image: UIImage(systemName: "rectangle.stack")) { _ in
                    // From the whole library, a month is a part that can be finished.
                    model.review(scope == .all ? .month(item.info.month) : scope, from: item.id)
                },
                UIAction(title: "Share", image: UIImage(systemName: "square.and.arrow.up")) { _ in
                    Task { await share([item]) }
                },
                UIAction(
                    title: isFavourite ? "Unfavourite" : "Favourite",
                    image: UIImage(systemName: isFavourite ? "heart.slash" : "heart")
                ) { _ in model.setFavourite(!isFavourite, for: [item]) },
                UIAction(
                    title: isQueued ? "Take out of Chute" : "Send to Chute",
                    image: UIImage(systemName: isQueued ? "tray.and.arrow.up" : "tray.and.arrow.down")
                ) { _ in model.setQueued(!isQueued, for: [item]) },
            ])
        }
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
        accessibilityTraits = .header
    }

    required init?(coder: NSCoder) { fatalError("Not used from a storyboard") }

    func set(_ title: String, count: Int) {
        let text = NSMutableAttributedString(string: title, attributes: [
            .font: UIFont.preferredFont(forTextStyle: .headline), .foregroundColor: UIColor.white,
        ])
        text.append(NSAttributedString(string: "   \(count.formatted())", attributes: [
            .font: UIFont.preferredFont(forTextStyle: .subheadline), .foregroundColor: UIColor(white: 0.65, alpha: 1),
        ]))
        label.attributedText = text
    }
}

final class GridCell: UICollectionViewCell {
    private let imageView = UIImageView()
    private let shade = CAGradientLayer()
    private let duration = UILabel()
    private let heart = UIImageView(image: UIImage(systemName: "heart.fill"))
    private let queued = UIImageView(image: UIImage(systemName: "tray.fill"))
    private let check = UIImageView()
    private var id: String?
    private var isCurrent = false
    private var request: PHImageRequestID?

    override init(frame: CGRect) {
        super.init(frame: frame)
        contentView.backgroundColor = UIColor(white: 0.13, alpha: 1)
        contentView.clipsToBounds = true
        imageView.contentMode = .scaleAspectFill
        imageView.clipsToBounds = true
        contentView.addSubview(imageView)
        shade.colors = [UIColor.clear.cgColor, UIColor(white: 0, alpha: 0.6).cgColor]
        contentView.layer.addSublayer(shade)
        duration.font = .monospacedDigitSystemFont(ofSize: 12, weight: .semibold)
        duration.textColor = .white
        duration.textAlignment = .right
        heart.tintColor = .white
        queued.tintColor = .black
        queued.backgroundColor = .queued
        queued.contentMode = .center
        queued.preferredSymbolConfiguration = UIImage.SymbolConfiguration(pointSize: 12, weight: .semibold)
        queued.clipsToBounds = true
        for view in [duration, heart, queued, check] { contentView.addSubview(view) }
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
        heart.frame = CGRect(x: 6, y: size.height - 20, width: 15, height: 14)
        queued.frame = CGRect(x: size.width - 30, y: 6, width: 24, height: 24)
        queued.layer.cornerRadius = 12
        check.frame = CGRect(x: 6, y: 6, width: 24, height: 24)
    }

    func load(_ item: Item, pixels: CGSize) {
        cancel()
        id = item.id
        accessibilityLabel = item.spoken
        request = Thumbnails.manager.requestImage(
            for: item.asset, targetSize: pixels, contentMode: .aspectFill, options: Thumbnails.options
        ) { [weak self] image, _ in
            // The cell may show another photo by now.
            guard let self, self.id == item.id, let image else { return }
            self.imageView.image = image
        }
    }

    func mark(note: String?, isFavourite: Bool, isQueued: Bool, isCurrent: Bool) {
        self.isCurrent = isCurrent
        setNeedsUpdateConfiguration()
        duration.text = note
        heart.isHidden = !isFavourite
        queued.isHidden = !isQueued
        imageView.alpha = isQueued ? 0.45 : 1
        shade.isHidden = duration.text == nil && heart.isHidden
        accessibilityValue = [isFavourite ? "favourite" : nil, isQueued ? "in the chute" : nil]
            .compactMap { $0 }.joined(separator: ", ")
    }

    override func updateConfiguration(using state: UICellConfigurationState) {
        super.updateConfiguration(using: state)
        check.isHidden = !state.isEditing
        check.image = UIImage(systemName: state.isSelected ? "checkmark.circle.fill" : "circle")
        check.tintColor = state.isSelected ? .queued : .white
        let isChosen = state.isEditing && state.isSelected
        contentView.layer.borderWidth = isChosen || isCurrent ? 3 : 0
        contentView.layer.borderColor = (isChosen ? UIColor.queued : .white).cgColor
    }

    override func prepareForReuse() {
        super.prepareForReuse()
        cancel()
        imageView.image = nil
    }

    private func cancel() {
        if let request { Thumbnails.manager.cancelImageRequest(request) }
        request = nil
        id = nil
    }
}
