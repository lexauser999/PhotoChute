import SwiftUI

/// Orange means queued, which can be undone. Red is only for the final deletion.
extension Color {
    static let canvas = Color(white: 0.05)
    static let surface = Color(red: 0.11, green: 0.11, blue: 0.118)
    static let subdued = Color(white: 0.65)
    static let queued = Color(red: 1, green: 0.573, blue: 0.188)
    static let kept = Color(red: 0.188, green: 0.82, blue: 0.345)
    static let deletion = Color(red: 0.784, green: 0.118, blue: 0.137)
}

/// A raised tile that dips when pressed.
struct TileButtonStyle: ButtonStyle {
    var fill = Color.surface
    @Environment(\.isEnabled) private var isEnabled

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .background(fill, in: RoundedRectangle(cornerRadius: 18, style: .continuous))
            .contentShape(Rectangle())
            .opacity(isEnabled ? 1 : 0.35)
            .scaleEffect(configuration.isPressed ? 0.95 : 1)
            .animation(.spring(response: 0.25, dampingFraction: 0.7), value: configuration.isPressed)
    }
}

@MainActor
enum Haptics {
    private static let impact = UIImpactFeedbackGenerator(style: .light)

    static func prepare() { impact.prepare() }
    static func tick() { impact.impactOccurred() }
    static func success() { UINotificationFeedbackGenerator().notificationOccurred(.success) }
}

extension Month {
    var title: String {
        guard self != .undated else { return "No date" }
        return date.formatted(.dateTime.month(.wide).year())
    }

    var name: String {
        guard self != .undated else { return "No date" }
        return date.formatted(.dateTime.month(.wide))
    }

    private var date: Date {
        Calendar(identifier: .gregorian).date(from: DateComponents(year: year, month: month, day: 15)) ?? Date()
    }
}

func photoCount(_ count: Int) -> String {
    count == 1 ? "1 photo" : "\(count.formatted()) photos"
}

extension View {
    func messageAlert(_ message: Binding<String?>) -> some View {
        alert(
            message.wrappedValue ?? "",
            isPresented: Binding(
                get: { message.wrappedValue != nil },
                set: { if !$0 { message.wrappedValue = nil } }
            )
        ) {
            Button("OK", role: .cancel) {}
        }
    }
}
