import SwiftUI

/// The trash: everything that waits to be deleted.
struct ChuteView: View {
    @ObservedObject var model: GalleryModel
    @Environment(\.dismiss) private var dismiss
    @AppStorage("trashOrder") private var order = Order.recent
    @State private var isSelecting = false
    @State private var selected: Set<String> = []
    @State private var sizes: [String: Int64] = [:]
    @State private var bytes: Int64 = 0
    @State private var free: Int64?
    @State private var hiddenFrames = 0
    /// How many are in someone's own albums.
    @State private var inAlbums = 0
    @State private var toast: Toast?

    private enum Order: String, CaseIterable {
        case recent, largest, date

        var title: String {
            switch self {
            case .recent: return "Recently Trashed"
            case .largest: return "Largest"
            case .date: return "Date Taken"
            }
        }
    }

    /// The latest first, unless someone wants it differently.
    private var items: [Item] {
        let latest = Array(model.chute.reversed())
        // Sorting must not mix up those that are equal.
        func sorted<Value: Comparable>(_ value: (Item) -> Value) -> [Item] {
            let all = latest.enumerated().map { (offset: $0.offset, item: $0.element, value: value($0.element)) }
            return all.sorted { $0.value == $1.value ? $0.offset < $1.offset : $0.value > $1.value }.map(\.item)
        }
        switch order {
        case .recent: return latest
        case .largest: return sorted { sizes[$0.id] ?? 0 }
        case .date: return sorted { $0.info.date ?? .distantPast }
        }
    }

    private let columns = [GridItem(.adaptive(minimum: 110), spacing: 2)]
    /// iOS can fail to answer a delete request, so waiting must not trap anyone here.
    private var isLocked: Bool { model.isEmptying && !model.isDeleteSlow }

    var body: some View {
        NavigationStack {
            Group {
                if model.chute.isEmpty { empty } else { grid }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .background(Color.canvas.ignoresSafeArea())
            .navigationTitle("Trash")
            .navigationBarTitleDisplayMode(.inline)
            .overlay(alignment: .bottom) { ToastView(toast: $toast).padding(.bottom, model.chute.isEmpty ? 24 : 110) }
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Close") { dismiss() }.disabled(isLocked)
                }
                if !model.chute.isEmpty {
                    ToolbarItem(placement: .primaryAction) {
                        Button(isSelecting ? "Done" : "Select") { endOrStart() }
                            .disabled(model.isEmptying)
                            .accessibilityIdentifier("chuteSelect")
                    }
                    ToolbarItem(placement: .primaryAction) {
                        Menu {
                            Picker("Order", selection: $order) { ForEach(Order.allCases, id: \.self) { Text($0.title) } }
                            Button { putAllBack() } label: { Label("Put All Back", systemImage: "arrow.uturn.backward") }
                        } label: { Image(systemName: "ellipsis") }
                            .disabled(model.isEmptying)
                            .accessibilityLabel("More")
                            .accessibilityIdentifier("chuteMore")
                    }
                }
            }
        }
        .preferredColorScheme(.dark)
        .appFont()
        .interactiveDismissDisabled(isLocked)
        .task(id: model.chute.count) { free = await VideoLibrary.freeSpace() }
        .task(id: model.chute.map(\.id)) {
            selected.formIntersection(model.chute.map(\.id))
            let assets = await model.withHiddenFrames(model.chute)
            if !Task.isCancelled { hiddenFrames = assets.count - model.chute.count }
            let found = await SizeIndex.shared.sizes(of: assets)
            if !Task.isCancelled {
                sizes = found
                bytes = found.values.reduce(0, +)
            }
            // A smaller copy is in the same albums, so nothing goes missing there.
            let ids = Set(model.chute.map(\.id).filter { !model.hasSmallerCopy($0) })
            let count = await PhotoLibrary.count(ofItemsInAlbums: ids)
            if !Task.isCancelled { inAlbums = count }
        }
    }

    private func endOrStart() {
        isSelecting.toggle()
        selected = []
    }

    private func putSelectedBack() {
        let items = model.chute.filter { selected.contains($0.id) }
        Task {
            guard let done = await model.putBack(items) else { return }
            endOrStart()
            toast = Toast(done.text) { model.takeBack(done.action) }
        }
    }

    private func putAllBack() {
        // Nobody looked at each of them, so they are as open or as kept as they were.
        Task {
            guard let done = await model.putBack(model.chute, asKept: false) else { return }
            toast = Toast(done.text) { model.takeBack(done.action) }
        }
    }

    private var empty: some View {
        EmptyNote(
            icon: model.lastDeleted > 0 ? "checkmark.circle.fill" : "trash",
            title: "The trash is empty",
            text: model.lastDeleted > 0
                ? "\(itemCount(model.lastDeleted)) deleted. The space is free once they leave Recently Deleted in the Photos app, after about 30 days."
                : "Swipe a photo up to put it here. Nothing is deleted until you empty the trash.",
            color: model.lastDeleted > 0 ? .kept : .subdued)
    }

    private var grid: some View {
        let items = self.items
        return ScrollView {
            VStack(spacing: 2) {
                Text(bytes > 0 ? "\(itemCount(items.count)), about \(sizeText(bytes))" : itemCount(items.count))
                    .font(.subheadline.monospacedDigit())
                if let free {
                    Text("\(sizeText(free)) free now. More once Recently Deleted is emptied too.")
                        .font(.footnote.monospacedDigit())
                        .accessibilityIdentifier("freeSpace")
                }
            }
            .multilineTextAlignment(.center)
            .foregroundColor(.subdued)
            .padding(.horizontal, 16).padding(.vertical, 8)
            LazyVGrid(columns: columns, spacing: 2) {
                ForEach(items) { tile($0, among: items) }
            }
        }
        .disabled(model.isEmptying)
        .safeAreaInset(edge: .bottom) { footer }
    }

    private func tile(_ item: Item, among items: [Item]) -> some View {
        let isChosen = selected.contains(item.id)
        return Button {
            guard isSelecting else { return Viewer.open(items.map(\.id), at: item.id, model: model) }
            Haptics.tick()
            if isChosen { selected.remove(item.id) } else { selected.insert(item.id) }
        } label: {
            Color.clear.aspectRatio(1, contentMode: .fit)
                .overlay { ThumbnailView(asset: item.asset) }
                .overlay(alignment: .bottomLeading) {
                    HStack(spacing: 5) {
                        if model.isFavourite(item) { Image(systemName: "heart.fill") }
                        if order == .largest, let size = sizes[item.id] {
                            Text(sizeText(size))
                        } else if item.info.kind == .video {
                            Text(durationText(item.info.duration))
                        }
                    }
                    .font(.caption.weight(.semibold).monospacedDigit())
                    .foregroundColor(.white).shadow(radius: 2).padding(7)
                }
                .overlay(alignment: .topLeading) {
                    if isSelecting {
                        Image(systemName: isChosen ? "checkmark.circle.fill" : "circle")
                            .font(.title3).foregroundColor(isChosen ? .blue : .white).shadow(radius: 2).padding(7)
                    }
                }
                .overlay { if isChosen { Rectangle().strokeBorder(.blue, lineWidth: 3) } }
        }
        .buttonStyle(CardButtonStyle())
        .accessibilityLabel(item.spoken)
        .accessibilityIdentifier("chuteItem")
        .accessibilityAddTraits(isChosen ? .isSelected : [])
        .overlay(alignment: .topTrailing) {
            if !isSelecting { putBackButton(item) }
        }
    }

    private func putBackButton(_ item: Item) -> some View {
        Button {
            Task {
                guard let done = await model.putBack([item]) else { return }
                toast = Toast(done.text) { model.takeBack(done.action) }
            }
        } label: {
            Image(systemName: "arrow.uturn.backward")
                .font(.footnote.bold()).foregroundColor(.white)
                .frame(width: 28, height: 28).background(.black.opacity(0.65), in: Circle())
                .frame(width: 44, height: 44).contentShape(Rectangle())
        }
        .accessibilityLabel("Put back, \(item.moment)")
        .accessibilityIdentifier("putBack")
    }

    @ViewBuilder private var footer: some View {
        if isSelecting {
            HStack(spacing: 10) {
                Button { selected = selected.count == model.chute.count ? [] : Set(model.chute.map(\.id)) } label: {
                    Text(selected.count == model.chute.count ? "Select none" : "Select all").font(.headline)
                        .frame(maxWidth: .infinity, minHeight: 54)
                }
                .buttonStyle(TileButtonStyle())
                Button { putSelectedBack() } label: {
                    Text(selected.isEmpty ? "Put back" : "Put back \(selected.count.formatted())")
                        .font(.headline.monospacedDigit()).foregroundColor(.black)
                        .frame(maxWidth: .infinity, minHeight: 54)
                }
                .buttonStyle(TileButtonStyle(fill: .white))
                .disabled(selected.isEmpty)
                .accessibilityIdentifier("putSelectedBack")
            }
            .padding(16)
            .background(Color.canvas.opacity(0.95).ignoresSafeArea())
        } else {
            deleting
        }
    }

    private var deleting: some View {
        let favourites = model.chute.filter { model.isFavourite($0) }.count
        let waiting = model.shrunkWaiting
        return VStack(spacing: 10) {
            if model.isDeleteSlow {
                Text("Still waiting for iOS. You can close this and keep reviewing. If nothing happens, reopen PhotoChute; your trash is saved.")
                    .font(.footnote)
            } else {
                if favourites > 0 {
                    Label("Includes \(favourites.formatted()) of your favourites", systemImage: "heart.fill")
                        .font(.footnote)
                }
                if inAlbums > 0 {
                    Label("\(inAlbums.formatted()) \(inAlbums == 1 ? "is" : "are") in your albums, and will be gone there too",
                          systemImage: "rectangle.stack.fill")
                        .font(.footnote)
                        .accessibilityIdentifier("albumWarning")
                }
            }
            if waiting.count > 0 {
                Label("\(sizeText(waiting.bytes)) saved by \(waiting.count.formatted()) smaller \(waiting.count == 1 ? "copy" : "copies")",
                      systemImage: "arrow.down.right.and.arrow.up.left")
                    .font(.footnote)
            }
            if hiddenFrames > 0 {
                Label("Also deletes \(hiddenFrames.formatted()) more burst frames", systemImage: "square.stack.3d.down.right")
                    .font(.footnote)
            }
            Button { Task { await model.emptyChute() } } label: {
                Text(model.isEmptying ? "Waiting for iOS…" : "Delete \(itemCount(model.chute.count))")
                    .font(.headline)
                    .foregroundColor(.white)
                    .frame(maxWidth: .infinity, minHeight: 54)
            }
            .buttonStyle(TileButtonStyle(fill: .deletion))
            .disabled(model.isEmptying)
            .accessibilityIdentifier("emptyChute")
        }
        .multilineTextAlignment(.center)
        .padding(16)
        .background {
            LinearGradient(stops: [
                .init(color: .canvas.opacity(0), location: 0), .init(color: .canvas.opacity(0.95), location: 0.3),
            ], startPoint: .top, endPoint: .bottom)
            .ignoresSafeArea()
        }
    }
}
