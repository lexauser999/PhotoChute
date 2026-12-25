import SwiftUI

/// Red is the trash. A solid dark red button is the only thing that deletes.
extension Color {
    static let canvas = Color(white: 0.075)
    static let surface = Color(white: 0.135)
    static let subdued = Color(white: 0.65)
    static let queued = Color(red: 1, green: 0.36, blue: 0.36)
    static let kept = Color(red: 0.188, green: 0.82, blue: 0.345)
    static let deletion = Color(red: 0.784, green: 0.118, blue: 0.137)

    // Soft tiles on the home screen, with dark text on them.
    static let ink = Color(white: 0.1)
    static let peach = Color(red: 0.97, green: 0.79, blue: 0.70)
    static let butter = Color(red: 0.98, green: 0.90, blue: 0.62)
    static let mint = Color(red: 0.74, green: 0.89, blue: 0.79)
    static let sky = Color(red: 0.74, green: 0.83, blue: 0.97)
    static let lilac = Color(red: 0.85, green: 0.79, blue: 0.96)
    static let rose = Color(red: 0.97, green: 0.78, blue: 0.84)
    static let sand = Color(red: 0.90, green: 0.87, blue: 0.81)
}

extension View {
    /// Rounded letters everywhere. Presented screens don't always take this over, so they ask again.
    @ViewBuilder func appFont() -> some View {
        if #available(iOS 16.1, *) { fontDesign(.rounded) } else { self }
    }

    /// The top of a tab: a large title that stays in place, with the trash beside it.
    func page(_ title: String, model: GalleryModel) -> some View {
        safeAreaInset(edge: .top, spacing: 0) {
            HStack {
                Text(title).font(.largeTitle.bold()).lineLimit(1).minimumScaleFactor(0.7)
                    .accessibilityAddTraits(.isHeader)
                Spacer()
                StatusButtons(model: model)
            }
            .padding(.horizontal, 16)
            .padding(.vertical, 6)
            .background(Color.canvas.ignoresSafeArea())
        }
        .background(Color.canvas.ignoresSafeArea())
        // Still names the back button of the screens after this one.
        .navigationTitle(title)
        .toolbar(.hidden, for: .navigationBar)
    }
}

extension UIFont {
    static func rounded(_ size: CGFloat, _ weight: UIFont.Weight) -> UIFont {
        let font = UIFont.systemFont(ofSize: size, weight: weight)
        return font.fontDescriptor.withDesign(.rounded).map { UIFont(descriptor: $0, size: size) } ?? font
    }
}

extension UIColor {
    static let canvas = UIColor(Color.canvas)
    static let queued = UIColor(Color.queued)
}

/// A raised tile that dips when pressed.
struct TileButtonStyle: ButtonStyle {
    var fill = Color.surface
    var radius: CGFloat = 18
    @Environment(\.isEnabled) private var isEnabled

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .background(fill, in: RoundedRectangle(cornerRadius: radius, style: .continuous))
            .contentShape(Rectangle())
            .opacity(isEnabled ? 1 : 0.35)
            .scaleEffect(configuration.isPressed ? 0.95 : 1)
            .animation(.spring(response: 0.25, dampingFraction: 0.7), value: configuration.isPressed)
    }
}

/// For whole cards: only the dip, no background.
struct CardButtonStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .contentShape(Rectangle())
            .scaleEffect(configuration.isPressed ? 0.97 : 1)
            .animation(.spring(response: 0.3, dampingFraction: 0.7), value: configuration.isPressed)
    }
}

struct ProgressLine: View {
    let done: Double
    var height: CGFloat = 4

    var body: some View {
        Capsule()
            .fill(.white.opacity(0.18))
            .frame(height: height)
            .overlay {
                GeometryReader { space in
                    Capsule().fill(.white).frame(width: space.size.width * min(1, max(0, done)))
                }
            }
            .accessibilityHidden(true)
    }
}

struct EmptyNote: View {
    let icon: String
    let title: String
    let text: String
    var color = Color.subdued

    var body: some View {
        VStack(spacing: 12) {
            Image(systemName: icon).font(.system(size: 52)).foregroundColor(color)
            Text(title).font(.title3.bold())
            Text(text).foregroundColor(.subdued)
        }
        .multilineTextAlignment(.center)
        .padding(32)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}

@MainActor
enum Haptics {
    private static let soft = UIImpactFeedbackGenerator(style: .soft)
    private static let impact = UIImpactFeedbackGenerator(style: .light)

    static func prepare() { impact.prepare() }
    static func tick() { impact.impactOccurred() }
    /// Softer, for "letting go does nothing now".
    static func release() { soft.impactOccurred(intensity: 0.6) }
    static func success() { UINotificationFeedbackGenerator().notificationOccurred(.success) }
}

/// Finds the screen that is in front, for things UIKit has to present.
@MainActor
enum Presenter {
    static var front: UIViewController? {
        let scenes = UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }
        var top = scenes.compactMap(\.keyWindow).first?.rootViewController
        while let next = top?.presentedViewController, !next.isBeingDismissed { top = next }
        return top
    }

    static func alert(_ message: String) {
        let alert = UIAlertController(title: nil, message: message, preferredStyle: .alert)
        alert.addAction(UIAlertAction(title: "OK", style: .cancel))
        front?.present(alert, animated: true)
    }
}

// MARK: Words and numbers

extension Month {
    var title: String {
        guard self != .undated else { return "No date" }
        return date.formatted(.dateTime.month(.wide).year())
    }

    var shortName: String {
        guard self != .undated else { return "No date" }
        return date.formatted(.dateTime.month(.abbreviated))
    }

    func dayText(_ day: Int) -> String {
        let parts = DateComponents(year: year, month: month, day: day, hour: 12)
        return (Calendar(identifier: .gregorian).date(from: parts) ?? date).formatted(date: .abbreviated, time: .omitted)
    }

    private var date: Date {
        Calendar(identifier: .gregorian).date(from: DateComponents(year: year, month: month, day: 15)) ?? Date()
    }
}

extension Category {
    var title: String {
        switch self {
        case .favourites: return "Favourites"
        case .videos: return "Videos"
        case .screenshots: return "Screenshots"
        case .livePhotos: return "Live Photos"
        case .screenRecordings: return "Screen Recordings"
        case .portraits: return "Portraits"
        case .panoramas: return "Panoramas"
        case .bursts: return "Bursts"
        case .onThisDay: return "On This Day"
        case .photos: return "Photos"
        }
    }

    var icon: String {
        switch self {
        case .favourites: return "heart"
        case .videos: return "video"
        case .screenshots: return "camera.viewfinder"
        case .livePhotos: return "livephoto"
        case .screenRecordings: return "record.circle"
        case .portraits: return "person.crop.circle"
        case .panoramas: return "pano"
        case .bursts: return "square.stack.3d.down.right"
        case .onThisDay: return "calendar"
        case .photos: return "photo"
        }
    }
}

extension Scope {
    var title: String {
        switch self {
        case .all: return "All items"
        case .recent: return "Recents"
        case .random: return "Random"
        case .longestVideos: return "Longest videos"
        case .largest: return "Largest files"
        case .quickSeries: return "Taken seconds apart"
        case .oldScreenshots: return "Old screenshots"
        case .shortVideos: return "Very short videos"
        case .largeVideos: return "Large videos"
        case .year(let year): return String(year)
        case .day(let month, let day): return month.dayText(day)
        case .month(let month): return month.title
        case .category(let category): return category.title
        case .album(_, let title): return title
        }
    }
}

extension Item {
    var day: String { info.date?.formatted(date: .long, time: .omitted) ?? "No date" }
    var time: String? { info.date?.formatted(date: .omitted, time: .shortened) }

    /// Short enough to fit beside other things: "Dec 14, 2026 at 4:20 PM" in the style of the region.
    var moment: String { info.date?.formatted(date: .abbreviated, time: .shortened) ?? "No date" }

    /// For VoiceOver.
    var spoken: String {
        let kind: String
        switch info.kind {
        case .video: kind = "Video, \(durationText(info.duration))"
        case .livePhoto: kind = "Live Photo"
        case .photo: kind = info.isScreenCapture ? "Screenshot" : "Photo"
        }
        return [kind, day, time].compactMap { $0 }.joined(separator: ", ")
    }
}

func itemCount(_ count: Int) -> String {
    count == 1 ? "1 item" : "\(count.formatted()) items"
}

func durationText(_ seconds: Double) -> String {
    let total = Int(seconds.rounded())
    let (hours, minutes, rest) = (total / 3600, total / 60 % 60, total % 60)
    return hours > 0
        ? String(format: "%d:%02d:%02d", hours, minutes, rest)
        : String(format: "%d:%02d", minutes, rest)
}

/// A short fact about one item.
struct Pill: View {
    let text: String
    var isQueued = false

    var body: some View {
        Text(text)
            .font(.caption.weight(.semibold).monospacedDigit())
            .foregroundColor(.white)
            .lineLimit(1)
            .padding(.horizontal, 8)
            .frame(minHeight: 22)
            .background(isQueued ? Color.deletion : .white.opacity(0.14), in: Capsule())
            .fixedSize()
    }
}

/// The size of one file. Empty until it is known, and it stays empty if iOS doesn't tell.
struct FileSizeText: View {
    let item: Item
    var isPill = false
    @State private var known: (id: String, bytes: Int64)?

    var body: some View {
        let text = known.flatMap { $0.id == item.id ? sizeText($0.bytes) : nil }
        ZStack {
            if let text { if isPill { Pill(text: text) } else { Text(text) } } else { Color.clear.frame(width: 1, height: 1) }
        }
        .task(id: item.id) {
            let bytes = await SizeIndex.shared.sizes(of: [item.asset])[item.id]
            if !Task.isCancelled { known = bytes.map { (item.id, $0) } }
        }
        .accessibilityIdentifier("fileSize")
    }
}

/// What kind of item this is, where the picture alone doesn't say.
struct FactPills: View {
    @ObservedObject var model: GalleryModel
    let item: Item
    @State private var frames: (id: String, count: Int)?

    var body: some View {
        HStack(spacing: 6) {
            if model.isQueued(item.id) { Pill(text: "In trash", isQueued: true) }
            FileSizeText(item: item, isPill: true)
            if item.info.isBurst {
                Pill(text: frames.flatMap { $0.id == item.id ? "Burst · \($0.count.formatted())" : nil } ?? "Burst")
                    .task(id: item.id) {
                        let asset = item.asset
                        let count = await Task.detached { PhotoLibrary.frames(of: asset).count }.value
                        if !Task.isCancelled { frames = (item.id, count) }
                    }
            }
            if item.info.isScreenCapture { Pill(text: item.info.kind == .video ? "Screen recording" : "Screenshot") }
            if item.info.isPanorama { Pill(text: "Panorama") }
        }
        // Larger text would push the photo off the screen.
        .dynamicTypeSize(...DynamicTypeSize.accessibility1)
    }
}

func sizeText(_ bytes: Int64) -> String { bytes.formatted(.byteCount(style: .file)) }
