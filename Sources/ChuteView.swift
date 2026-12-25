import SwiftUI

struct ChuteView: View {
    @ObservedObject var model: GalleryModel
    @Environment(\.dismiss) private var dismiss

    private let columns = [GridItem(.adaptive(minimum: 100), spacing: 2)]

    var body: some View {
        NavigationStack {
            Group {
                if model.chute.isEmpty {
                    Text("The chute is empty").foregroundColor(.secondary)
                } else {
                    grid
                }
            }
            .navigationTitle("Chute")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Close") { dismiss() }.disabled(model.isEmptying)
                }
            }
        }
        .interactiveDismissDisabled(model.isEmptying)
        .messageAlert($model.alertMessage)
    }

    private var grid: some View {
        ScrollView {
            Text("Tap a photo to put it back.")
                .font(.footnote)
                .foregroundColor(.secondary)
                .padding(.top, 8)
            LazyVGrid(columns: columns, spacing: 2) {
                ForEach(model.chute, id: \.localIdentifier) { asset in
                    Button { model.putBack(asset) } label: { ThumbnailView(asset: asset) }
                        .buttonStyle(.plain)
                        .accessibilityLabel("Put back photo")
                }
            }
        }
        .disabled(model.isEmptying)
        .safeAreaInset(edge: .bottom) {
            Button(role: .destructive) {
                Task { await model.emptyChute() }
            } label: {
                Text("Empty chute (\(model.chute.count))")
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 6)
            }
            .buttonStyle(.borderedProminent)
            .tint(.red)
            .disabled(model.isEmptying)
            .accessibilityIdentifier("emptyChute")
            .padding()
            .background(.bar)
        }
    }
}
