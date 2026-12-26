import SwiftUI

/// Puts items into someone's own albums, or takes them out again. That never deletes or decides anything.
struct AlbumPicker: View {
    let items: [Item]
    @ObservedObject var model: GalleryModel
    var onChange: (String) -> Void = { _ in }
    /// Albums that hold all of the items.
    @State private var chosen: Set<String>?
    @State private var isNaming = false
    @State private var name = ""
    @Environment(\.dismiss) private var dismiss

    private static let recentKey = "recentAlbums"

    private var albums: [Album] {
        let recent = UserDefaults.standard.stringArray(forKey: Self.recentKey) ?? []
        return model.albums.filter { !$0.isSmart }.sorted {
            (recent.firstIndex(of: $0.id) ?? .max, $0.title.lowercased()) < (recent.firstIndex(of: $1.id) ?? .max, $1.title.lowercased())
        }
    }

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(spacing: 8) {
                    if model.isLimited {
                        EmptyNote(icon: "lock", title: "Albums need access to all photos", text: "You can change that in Settings.")
                    } else {
                        Button { isNaming = true } label: {
                            row(title: "New album", count: nil, isOn: false) { Image(systemName: "plus").font(.title3.bold()) }
                        }
                        .accessibilityIdentifier("newAlbum")
                        ForEach(albums) { album in
                            Button { toggle(album) } label: {
                                row(title: album.title, count: album.count, isOn: chosen?.contains(album.id) == true) {
                                    ThumbnailView(asset: album.cover, pixels: 200)
                                }
                            }
                            .disabled(chosen == nil)
                            .accessibilityIdentifier("pickAlbum")
                        }
                    }
                }
                .buttonStyle(CardButtonStyle())
                .padding(16)
            }
            .background(Color.canvas.ignoresSafeArea())
            .foregroundColor(.white)
            .navigationTitle(items.count == 1 ? "Add to Album" : "Add \(itemCount(items.count))")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("Done") { dismiss() }.accessibilityIdentifier("closeAlbums")
                }
            }
        }
        .preferredColorScheme(.dark)
        .appFont()
        .presentationDetents([.medium, .large])
        .task { chosen = await PhotoLibrary.albums(holding: items.map(\.id)) }
        .alert("New album", isPresented: $isNaming) {
            TextField("Name", text: $name)
            Button("Cancel", role: .cancel) { name = "" }
            Button("Create") { create() }
        }
    }

    private func row<Icon: View>(title: String, count: Int?, isOn: Bool, @ViewBuilder icon: () -> Icon) -> some View {
        HStack(spacing: 14) {
            icon().frame(width: 52, height: 52).background(Color.white.opacity(0.08))
                .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
            VStack(alignment: .leading, spacing: 2) {
                Text(title).font(.headline).lineLimit(1)
                if let count { Text(itemCount(count)).font(.subheadline.monospacedDigit()).foregroundColor(.subdued) }
            }
            Spacer()
            if count != nil {
                Image(systemName: isOn ? "checkmark.circle.fill" : "circle").font(.title3).foregroundColor(isOn ? .kept : .subdued)
            }
        }
        .padding(10)
        .background(Color.surface, in: RoundedRectangle(cornerRadius: 18, style: .continuous))
        .accessibilityElement(children: .combine)
        .accessibilityAddTraits(isOn ? .isSelected : [])
    }

    private func toggle(_ album: Album) {
        let isIn = chosen?.contains(album.id) != true
        if isIn { chosen?.insert(album.id) } else { chosen?.remove(album.id) }
        Haptics.tick()
        Task {
            do {
                try await PhotoLibrary.setInAlbum(isIn, items.map(\.id), album: album.id)
                if isIn { remember(album.id) }
                onChange(isIn ? "Added to \(album.title)" : "Taken out of \(album.title)")
            } catch {
                if isIn { chosen?.remove(album.id) } else { chosen?.insert(album.id) }
                Presenter.alert("The album couldn't be changed. \(error.localizedDescription)")
            }
        }
    }

    private func remember(_ id: String) {
        let old = UserDefaults.standard.stringArray(forKey: Self.recentKey) ?? []
        UserDefaults.standard.set(Array(([id] + old.filter { $0 != id }).prefix(8)), forKey: Self.recentKey)
    }

    private func create() {
        let title = name.trimmingCharacters(in: .whitespacesAndNewlines)
        name = ""
        guard !title.isEmpty else { return }
        Task {
            do {
                try await PhotoLibrary.makeAlbum(title, with: items.map(\.id))
                Haptics.success()
                onChange("Added to \(title)")
                dismiss()
            } catch {
                Presenter.alert("The album couldn't be made. \(error.localizedDescription)")
            }
        }
    }
}
