import SwiftUI

/// Picks what to review, and shows which months are finished.
struct MonthsView: View {
    @ObservedObject var model: GalleryModel
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        let months = model.months
        let years = Dictionary(grouping: months, by: \.month.year)
        NavigationStack {
            List {
                Section {
                    row(nil, name: "All photos", total: months.reduce(0) { $0 + $1.total },
                        left: months.reduce(0) { $0 + $1.left }) {
                        Image(systemName: "photo.stack").font(.title3)
                            .frame(maxWidth: .infinity, maxHeight: .infinity)
                            .background(Color.white.opacity(0.08))
                    }
                }
                ForEach(years.keys.sorted(by: >), id: \.self) { year in
                    Section(year == 0 ? "Other" : String(year)) {
                        ForEach(years[year] ?? []) { item in
                            row(item.month, name: item.month.name, total: item.total, left: item.left) {
                                ThumbnailView(asset: item.cover)
                            }
                        }
                    }
                }
            }
            .scrollContentBackground(.hidden)
            .background(Color.canvas.ignoresSafeArea())
            .navigationTitle("Months")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Close") { dismiss() } }
            }
        }
        .preferredColorScheme(.dark)
    }

    private func row<Cover: View>(
        _ month: Month?, name: String, total: Int, left: Int, @ViewBuilder cover: () -> Cover
    ) -> some View {
        Button {
            model.select(month)
            dismiss()
        } label: {
            HStack(spacing: 14) {
                cover()
                    .frame(width: 52, height: 52)
                    .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
                    .opacity(left == 0 ? 0.5 : 1)
                VStack(alignment: .leading, spacing: 3) {
                    Text(name).font(.headline).foregroundColor(left == 0 ? .subdued : .white)
                    Text(left == 0 ? "Done" : "\(left.formatted()) of \(total.formatted()) left")
                        .font(.subheadline.monospacedDigit())
                        .foregroundColor(.subdued)
                }
                Spacer()
                ring(done: total == 0 ? 0 : 1 - Double(left) / Double(total))
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityElement(children: .combine)
        .accessibilityAddTraits(month == model.selectedMonth ? [.isButton, .isSelected] : .isButton)
        .accessibilityIdentifier(month == nil ? "allPhotos" : "month")
        .listRowBackground(month == model.selectedMonth ? Color.white.opacity(0.14) : Color.surface)
    }

    @ViewBuilder private func ring(done: Double) -> some View {
        if done >= 1 {
            Image(systemName: "checkmark.circle.fill").font(.title2).foregroundColor(.kept)
        } else {
            ZStack {
                Circle().stroke(.white.opacity(0.15), lineWidth: 3)
                Circle().trim(from: 0, to: done)
                    .stroke(.white, style: StrokeStyle(lineWidth: 3, lineCap: .round))
                    .rotationEffect(.degrees(-90))
            }
            .frame(width: 22, height: 22)
        }
    }
}
