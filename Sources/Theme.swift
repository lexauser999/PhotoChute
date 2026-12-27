import Photos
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
    static let butter = Color(red: 0.98, green: 0.90, blue: 0.62)
    static let mint = Color(red: 0.74, green: 0.89, blue: 0.79)
    static let sky = Color(red: 0.74, green: 0.83, blue: 0.97)
    static let lilac = Color(red: 0.85, green: 0.79, blue: 0.96)
    static let rose = Color(red: 0.97, green: 0.78, blue: 0.84)
    static let aqua = Color(red: 0.69, green: 0.88, blue: 0.89)
    static let sand = Color(red: 0.90, green: 0.87, blue: 0.81)
}

extension View {
    /// Rounded letters everywhere. Presented screens don't always take this over, so they ask again.
    func appFont() -> some View { fontDesign(.rounded) }

    /// Keeps white text readable on any photo, also on a white one.
    func shadedForText() -> some View {
        overlay {
            LinearGradient(stops: [
                .init(color: .clear, location: 0.2), .init(color: .black.opacity(0.6), location: 0.6),
                .init(color: .black.opacity(0.8), location: 1),
            ], startPoint: .top, endPoint: .bottom)
        }
    }

    /// The top of a tab: a large title that stays in place, with the trash beside it.
    func page<Extra: View>(
        _ title: String, model: GalleryModel, @ViewBuilder extra: () -> Extra = { EmptyView() }
    ) -> some View {
        safeAreaInset(edge: .top, spacing: 0) {
            HStack {
                Text(title).font(.largeTitle.bold()).lineLimit(1).minimumScaleFactor(0.7)
                    .accessibilityAddTraits(.isHeader)
                Spacer()
                extra()
                StatusButtons(model: model)
            }
            .dynamicTypeSize(...DynamicTypeSize.accessibility1)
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

/// A short message, with one thing to do about it at most.
struct Toast: Equatable {
    let text: String
    let undo: (() -> Void)?
    let key = UUID()

    init(_ text: String, undo: (() -> Void)? = nil) {
        self.text = text
        self.undo = undo
    }

    static func == (a: Toast, b: Toast) -> Bool { a.key == b.key }
}

/// Goes away by itself, later if there is something to tap.
struct ToastView: View {
    @Binding var toast: Toast?

    var body: some View {
        ZStack {
            if let toast {
                HStack(spacing: 14) {
                    Text(toast.text).font(.subheadline.weight(.semibold)).foregroundColor(.white)
                        .accessibilityIdentifier("toast")
                    if let undo = toast.undo {
                        Button {
                            undo()
                            Haptics.tick()
                            self.toast = nil
                        } label: {
                            Text("Undo").font(.subheadline.bold()).foregroundColor(.ink)
                                .padding(.horizontal, 14).frame(minHeight: 34).background(.white, in: Capsule())
                                .frame(minHeight: 44).contentShape(Rectangle())
                        }
                        .accessibilityIdentifier("toastUndo")
                    }
                }
                .padding(.leading, 18).padding(.trailing, toast.undo == nil ? 18 : 8)
                .frame(minHeight: 44)
                .background(.black.opacity(0.85), in: Capsule())
                .overlay { Capsule().strokeBorder(.white.opacity(0.15)) }
                .padding(.horizontal, 16)
                .transition(.opacity)
            }
        }
        .animation(.easeOut(duration: 0.2), value: toast)
        .task(id: toast?.key) {
            guard let toast else { return }
            UIAccessibility.post(notification: .announcement, argument: toast.text)
            // VoiceOver takes longer to get to the button.
            let seconds: Double = toast.undo == nil ? 1.8 : UIAccessibility.isVoiceOverRunning ? 15 : 5
            try? await Task.sleep(nanoseconds: UInt64(seconds * 1_000_000_000))
            if !Task.isCancelled { self.toast = nil }
        }
    }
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
        Task { await show(alert) }
    }

    /// Asks something that can also be cancelled. Returns which answer it was. Nil also if it couldn't be asked, so
    /// nothing ever happens without an answer.
    static func ask(_ title: String, _ message: String, _ answers: [(title: String, style: UIAlertAction.Style)]) async -> Int? {
        await withCheckedContinuation { done in
            let answer = Answer(done)
            let alert = UIAlertController(title: title, message: message, preferredStyle: .alert)
            for (index, choice) in answers.enumerated() {
                alert.addAction(UIAlertAction(title: choice.title, style: choice.style) { _ in answer.give(index) })
            }
            alert.addAction(UIAlertAction(title: "Cancel", style: .cancel) { _ in answer.give(nil) })
            Task { await show(alert) }
        }
    }

    /// While a page opens or closes, iOS ignores everything that is to be shown. So this waits, and looks whether it worked.
    private static func show(_ alert: UIAlertController) async {
        for _ in 0..<100 {
            if let front, front.presentedViewController == nil, !front.isBeingPresented, !front.isBeingDismissed,
               front.viewIfLoaded?.window != nil {
                front.present(alert, animated: true)
                if alert.presentingViewController != nil { return }
            }
            try? await Task.sleep(nanoseconds: 100_000_000)
        }
    }

    /// Answers exactly once. Without a tap, it does so when the question is gone.
    private final class Answer: @unchecked Sendable {
        private let lock = NSLock()
        private var done: CheckedContinuation<Int?, Never>?

        init(_ done: CheckedContinuation<Int?, Never>) { self.done = done }
        deinit { give(nil) }

        func give(_ index: Int?) {
            let waiting = lock.withLock {
                defer { done = nil }
                return done
            }
            waiting?.resume(returning: index)
        }
    }
}

/// What went wrong, in words that say what to do. `localizedDescription` is often only a number.
func plainText(_ error: Error) -> String {
    if VideoLibrary.isFull(error) { return "There isn't enough free space on this iPhone." }
    let code = error as NSError
    if let error = error as? PHPhotosError {
        switch error.code {
        case .networkAccessRequired, .networkError: return "It couldn't be loaded from iCloud. Check your connection and try again."
        case .accessRestricted, .accessUserDenied: return "PhotoChute isn't allowed to change your photos. You can allow it in the Settings app."
        default: break
        }
    }
    if code.domain == NSURLErrorDomain { return "Check your connection and try again." }
    // Words of our own, and what iOS says about files, can be understood.
    if error is LocalizedError || (code.domain == NSCocoaErrorDomain && code.userInfo[NSFilePathErrorKey] != nil) {
        return error.localizedDescription
    }
    let name = code.domain.replacingOccurrences(of: "ErrorDomain", with: "")
    return "iOS reported a problem. Try again, or restart your iPhone if it stays that way. (\(name) \(code.code))"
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
        case .screenRecordings: return "Screen recordings"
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
        case .largest: return "Largest files"
        case .similar: return "Similar photos"
        case .oldScreenshots: return "Old screenshots"
        case .shortVideos: return "Short videos"
        case .year(let year): return String(year)
        case .day(let month, let day): return month.dayText(day)
        case .month(let month): return month.title
        case .category(let category): return category.title
        case .album(_, let title): return title
        }
    }
}

extension Scope {
    /// Where it matters which videos were made smaller.
    var isAboutSize: Bool {
        switch self {
        case .largest, .category(.videos): return true
        default: return false
        }
    }
}

extension MediaFilter {
    var title: String {
        switch self {
        case .all: return "All"
        case .open: return "Not decided"
        case .videos: return "Videos"
        case .photos: return "Photos"
        case .livePhotos: return "Live Photos"
        case .screenshots: return "Screenshots"
        }
    }
}

extension ShrinkState.Kind {
    var title: String {
        switch self {
        case .lots: return "Lots to save"
        case .some: return "Some to save"
        case .compact: return "Already compact"
        case .made: return "Made smaller"
        case .impossible: return "Not possible"
        }
    }
}

extension Deck {
    var title: String {
        switch part {
        case .all: return scope.title
        case .livePhotos: return scope.title + ", Live Photos"
        default: return scope.title + ", " + part.title.lowercased()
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
    var icon: String?

    var body: some View {
        HStack(spacing: 4) {
            Text(text)
            if let icon { Image(systemName: icon).font(.system(size: 9, weight: .bold)) }
        }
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
    var icon: String?
    /// Makes it a button, once there is something to read on it.
    var onTap: (() -> Void)?
    @State private var known: (id: String, bytes: Int64)?

    var body: some View {
        let text = known.flatMap { $0.id == item.id ? sizeText($0.bytes) : nil }
        ZStack {
            if let text {
                if isPill {
                    PillButton(action: onTap, id: "sizePill", hint: "Shows how much smaller it could be") { Pill(text: text, icon: icon) }
                } else {
                    Text(text)
                }
            } else { Color.clear.frame(width: 1, height: 1) }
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
    /// These make the pills buttons.
    var onTrash: (() -> Void)?
    var onShrink: (() -> Void)?
    var onBurst: (() -> Void)?
    @State private var frames: (id: String, count: Int)?

    var body: some View {
        HStack(spacing: 6) {
            let isQueued = model.isQueued(item.id)
            if isQueued {
                PillButton(action: onTrash, id: "inTrash", hint: "Takes it out of the trash") { Pill(text: "In trash", isQueued: true, icon: onTrash == nil ? nil : "arrow.uturn.backward") }
            }
            let canShrink = onShrink != nil && item.info.kind != .photo && !isQueued
            FileSizeText(item: item, isPill: true, icon: canShrink
                ? item.info.kind == .video ? "arrow.down.right.and.arrow.up.left" : "livephoto.slash" : nil,
                onTap: canShrink ? onShrink : nil)
            if model.madeFrom(item.id) != nil {
                Pill(text: "Made smaller", icon: "checkmark").accessibilityIdentifier("madeSmaller")
            } else if !isQueued, model.hasSmallerCopy(item.id) {
                Pill(text: "Has a smaller copy")
            }
            if item.info.kind == .livePhoto {
                PillButton(action: canShrink ? onShrink : nil, id: "livePill", hint: "Offers to keep only the photo") { Pill(text: "Live") }
            }
            if item.info.isBurst {
                PillButton(action: onBurst, id: "burstPill", hint: "Shows its frames") {
                    Pill(text: frames.flatMap { $0.id == item.id ? "Burst · \($0.count.formatted())" : nil } ?? "Burst",
                         icon: onBurst == nil ? nil : "chevron.right")
                }
                    .task(id: item.id) {
                        let asset = item.asset
                        let count = await Aside.run { PhotoLibrary.frames(of: asset).count }
                        if !Task.isCancelled { frames = (item.id, count) }
                    }
            }
            if item.info.isScreenCapture { Pill(text: item.info.kind == .video ? "Screen recording" : "Screenshot") }
            if item.info.isPanorama { Pill(text: "Panorama") }
        }
        // Larger text would push the photo off the screen.
        .dynamicTypeSize(...DynamicTypeSize.xLarge)
    }
}

/// A label that can be tapped if there is something to do. Easier to hit than it looks.
private struct PillButton<Label: View>: View {
    let action: (() -> Void)?
    let id: String
    let hint: String
    @ViewBuilder let label: () -> Label

    var body: some View {
        if let action {
            Button(action: action) { label().padding(.vertical, 10).contentShape(Rectangle()) }
                .buttonStyle(.plain).padding(.vertical, -10)
                .accessibilityHint(hint)
                .accessibilityIdentifier(id)
        } else {
            label()
        }
    }
}

/// One of several choices in a row.
struct Chip: View {
    let text: String
    let isOn: Bool
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            Text(text).font(.subheadline.weight(.semibold).monospacedDigit()).lineLimit(1)
                .foregroundColor(isOn ? .ink : .white)
                .padding(.horizontal, 14).frame(minHeight: 34)
                .background(isOn ? .white : Color(white: 0.2), in: Capsule())
                .frame(minHeight: 44).contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(isOn ? .isSelected : [])
    }
}

func sizeText(_ bytes: Int64) -> String { bytes.formatted(.byteCount(style: .file)) }
