import SwiftUI
import UniformTypeIdentifiers

/// Saves everything the app remembers to a file, and reads it back.
struct BackupCard: View {
    let model: GalleryModel
    @AppStorage("lastBackup") private var lastBackup = 0.0
    @State private var file: BackupFile?
    @State private var isSaving = false
    @State private var isOpening = false
    @State private var isBusy = false

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text("What you kept, what is in the trash and your totals, in a small file. Your photos aren't in it. Deleting PhotoChute also deletes its progress, so save the file somewhere else, such as iCloud Drive.")
                .font(.footnote).foregroundColor(.subdued)
            HStack(spacing: 10) {
                button("Save backup", icon: "square.and.arrow.up", id: "backupSave") {
                    run {
                        file = BackupFile(data: try await model.makeBackup())
                        isSaving = true
                    }
                }
                button("Restore", icon: "square.and.arrow.down", id: "backupRestore") { isOpening = true }
            }
            if lastBackup > 0 {
                Text("Last saved \(Date(timeIntervalSince1970: lastBackup).formatted(date: .abbreviated, time: .shortened))")
                    .font(.footnote.monospacedDigit()).foregroundColor(.subdued)
                    .accessibilityIdentifier("lastBackup")
            }
        }
        .disabled(isBusy)
        .fileExporter(
            isPresented: $isSaving, document: file, contentType: .json,
            defaultFilename: "PhotoChute \(Date().formatted(.iso8601.year().month().day()))"
        ) { result in
            file = nil
            switch result {
            case .success: lastBackup = Date().timeIntervalSince1970
            case .failure(let error): Presenter.alert("The backup couldn't be saved. \(error.localizedDescription)")
            }
        }
        .fileImporter(isPresented: $isOpening, allowedContentTypes: [.json]) { result in
            guard case .success(let url) = result else { return }
            run {
                let data = try await Task.detached {
                    // Files outside the app are locked until asked for.
                    let isOpen = url.startAccessingSecurityScopedResource()
                    defer { if isOpen { url.stopAccessingSecurityScopedResource() } }
                    return try Data(contentsOf: url)
                }.value
                Presenter.alert(try await model.restore(data))
            }
        }
    }

    private func run(_ work: @escaping () async throws -> Void) {
        isBusy = true
        Task {
            do {
                try await work()
            } catch Backup.Problem.newer {
                Presenter.alert("This backup is from a newer version of PhotoChute.")
            } catch is DecodingError {
                Presenter.alert("This file isn't a backup from PhotoChute.")
            } catch {
                Presenter.alert("That didn't work. \(error.localizedDescription)")
            }
            isBusy = false
        }
    }

    private func button(_ title: String, icon: String, id: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Label(title, systemImage: icon).font(.subheadline.weight(.semibold)).foregroundColor(.white)
                .lineLimit(1).minimumScaleFactor(0.7).padding(.horizontal, 8)
                .frame(maxWidth: .infinity, minHeight: 46)
        }
        .buttonStyle(TileButtonStyle(fill: .white.opacity(0.1), radius: 12))
        .accessibilityIdentifier(id)
    }
}

struct BackupFile: FileDocument {
    static let readableContentTypes = [UTType.json]
    let data: Data

    init(data: Data) { self.data = data }

    init(configuration: ReadConfiguration) throws { data = configuration.file.regularFileContents ?? Data() }

    func fileWrapper(configuration: WriteConfiguration) throws -> FileWrapper { FileWrapper(regularFileWithContents: data) }
}
