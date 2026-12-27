import SwiftUI
import UserNotifications

/// Tells before iOS stops opening the app, because then nothing can be done from inside it any more.
@MainActor
final class SignatureWatch: ObservableObject {
    static let shared = SignatureWatch()

    /// Nil if it isn't known, or so far away that it doesn't matter.
    let expires: Date?
    @Published private(set) var isReminding = UserDefaults.standard.bool(forKey: key)
    /// When the reminder comes, or why it doesn't. Only once iOS has accepted it.
    @Published private(set) var note: String?

    private static let key = "remindsOfEnd"
    private static let ids = ["signature-0", "signature-1"]

    private init() {
        var found = Bundle.main.url(forResource: "embedded", withExtension: "mobileprovision")
            .flatMap { try? Data(contentsOf: $0) }.flatMap(Signature.expires(in:))
        #if DEBUG
        // The simulator doesn't need a signature.
        let hours = UserDefaults.standard.double(forKey: "signatureHours")
        if hours > 0 { found = Date().addingTimeInterval(hours * 3600) }
        #endif
        expires = found.flatMap { Signature.isWorthTelling($0, now: Date()) ? $0 : nil }
        // Installing it again moves the end.
        if isReminding { Task { await schedule() } }
    }

    /// In the last day.
    var isUrgent: Bool { expires.map { $0.timeIntervalSinceNow < 86_400 } ?? false }

    var remaining: String? {
        expires.map { $0 > Date() ? $0.formatted(.relative(presentation: .numeric)) : "now" }
    }

    func setReminding(_ isOn: Bool) async {
        // Right away, so the switch doesn't jump back while iOS asks.
        isReminding = isOn
        if isOn {
            guard (try? await UNUserNotificationCenter.current().requestAuthorization(options: [.alert, .sound])) == true else {
                isReminding = false
                Presenter.alert("Notifications are off for PhotoChute. You can allow them in the Settings app.")
                return
            }
            // Switched off again in the meantime.
            guard isReminding else { return }
        }
        UserDefaults.standard.set(isOn, forKey: Self.key)
        await schedule()
    }

    private func schedule() async {
        let center = UNUserNotificationCenter.current()
        center.removePendingNotificationRequests(withIdentifiers: Self.ids)
        note = nil
        guard isReminding, let expires else { return }
        // Can be switched off in the Settings app at any time.
        guard await center.notificationSettings().authorizationStatus != .denied else {
            if isReminding { note = "Notifications are off for PhotoChute in the Settings app." }
            return
        }
        var first: Date?
        for (id, date) in zip(Self.ids, Signature.reminders(before: expires, now: Date())) {
            let content = UNMutableNotificationContent()
            content.title = "PhotoChute stops opening soon"
            content.body = "Install it again with Sideloadly before \(expires.formatted(date: .abbreviated, time: .shortened)). Don't delete the app, or your progress is lost."
            content.sound = .default
            let isAdded = (try? await center.add(UNNotificationRequest(
                identifier: id, content: content,
                trigger: UNTimeIntervalNotificationTrigger(timeInterval: max(1, date.timeIntervalSinceNow), repeats: false)))) != nil
            if isAdded, first == nil { first = date }
        }
        // Switched off again in the meantime.
        guard isReminding else { return center.removePendingNotificationRequests(withIdentifiers: Self.ids) }
        note = first.map { "You'll be reminded on \($0.formatted(date: .abbreviated, time: .shortened))." }
            ?? "There is too little time left for a reminder."
    }
}

/// On the home screen during the last day.
struct SignatureNotice: View {
    @ObservedObject private var watch = SignatureWatch.shared

    var body: some View {
        if watch.isUrgent, let remaining = watch.remaining {
            Label("PhotoChute stops opening \(remaining). Install it again with Sideloadly. Your progress stays if you don't delete the app.",
                  systemImage: "clock.badge.exclamationmark")
                .font(.footnote).multilineTextAlignment(.leading)
                .padding(14).frame(maxWidth: .infinity, alignment: .leading)
                .background(Color.surface, in: RoundedRectangle(cornerRadius: 18, style: .continuous))
                .accessibilityIdentifier("signatureNotice")
        }
    }
}
