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
    /// Only the latest attempt counts.
    private var attempt = 0
    /// What was answered to the question whether notifications are allowed.
    private var permission: Bool?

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
            // Green alone would look as if it was settled.
            note = "Waiting for iOS to allow notifications…"
            let isAllowed = await ask()
            // Switched off again in the meantime.
            guard isReminding else { return }
            guard isAllowed else {
                isReminding = false
                note = nil
                Presenter.alert("Notifications are off for PhotoChute. You can allow them in the Settings app.")
                return
            }
        }
        UserDefaults.standard.set(isOn, forKey: Self.key)
        await schedule()
    }

    /// iOS sometimes loses this request and never shows its question, at least on a new simulated iPhone.
    /// So this asks again after 8 seconds. Whether that brings the question back hasn't been seen yet.
    private func ask() async -> Bool {
        permission = nil
        var ticks = 0
        while permission == nil, isReminding {
            // The app isn't active while the question is on screen, and a second one would only be in the way.
            if ticks == 0 || UIApplication.shared.applicationState == .active {
                if ticks % 32 == 0, ticks < 128 {
                    Task {
                        let isGranted = (try? await UNUserNotificationCenter.current()
                            .requestAuthorization(options: [.alert, .sound])) == true
                        if permission == nil { permission = isGranted }
                    }
                }
                if ticks == 160 { note = "iOS doesn't answer. Reopen PhotoChute and try again." }
                ticks += 1
            }
            try? await Task.sleep(nanoseconds: 250_000_000)
        }
        return permission == true
    }

    private func schedule() async {
        attempt += 1
        let attempt = attempt
        let center = UNUserNotificationCenter.current()
        center.removePendingNotificationRequests(withIdentifiers: Self.ids)
        note = nil
        guard isReminding, let expires else { return }
        // Can be switched off in the Settings app at any time.
        guard await center.notificationSettings().authorizationStatus != .denied else {
            if attempt == self.attempt { note = "Notifications are off for PhotoChute in the Settings app." }
            return
        }
        var first: Date?
        var refusal: Error?
        for (id, date) in zip(Self.ids, Signature.reminders(before: expires, now: Date())) {
            let content = UNMutableNotificationContent()
            content.title = "PhotoChute stops opening soon"
            content.body = "Install it again with Sideloadly before \(expires.formatted(date: .abbreviated, time: .shortened)). Don't delete the app, or your progress is lost."
            content.sound = .default
            // Just after someone allows it, iOS can still refuse for a moment.
            for wait in [0, 1, 2, 4] {
                try? await Task.sleep(nanoseconds: UInt64(wait) * 1_000_000_000)
                guard attempt == self.attempt else { return }
                do {
                    try await center.add(UNNotificationRequest(
                        identifier: id, content: content,
                        trigger: UNTimeIntervalNotificationTrigger(timeInterval: max(1, date.timeIntervalSinceNow), repeats: false)))
                    if first == nil { first = date }
                    break
                } catch { refusal = error }
            }
        }
        guard attempt == self.attempt else {
            // Switched off again in the meantime.
            if !isReminding { center.removePendingNotificationRequests(withIdentifiers: Self.ids) }
            return
        }
        if let first {
            note = "You'll be reminded on \(first.formatted(date: .abbreviated, time: .shortened))."
        } else if let refusal = refusal as NSError? {
            note = "iOS didn't accept the reminder. Switch it off and on to try again. (\(refusal.domain) \(refusal.code))"
        } else {
            note = "There is too little time left for a reminder."
        }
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
