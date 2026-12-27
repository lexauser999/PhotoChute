import BackgroundTasks
import UIKit

/// Lets work that someone started go on after the app was left. New in iOS 26, which shows the progress on the
/// Lock Screen and may end it at any time. A trial: what iOS really did is written down, to be read in Insights.
@MainActor
final class BackgroundWork {
    static let shared = BackgroundWork()

    private static let identifier = "com.photochute.app.shrink"
    static let settingKey = "worksOutside"
    private static let notesKey = "outsideNotes"

    /// iOS has taken it on.
    private(set) var isActive = false
    /// iOS wants it to stop now.
    var onStop: () -> Void = {}
    /// Of type BGContinuedProcessingTask, which older versions don't know.
    private var task: AnyObject?
    private var isRegistered = false
    private var isAsked = false
    private var leftAt: (time: Date, progress: Double)?

    static var isPossible: Bool { if #available(iOS 26, *) { return true } else { return false } }

    private var isWanted: Bool { UserDefaults.standard.object(forKey: Self.settingKey) as? Bool ?? true }

    /// Has to be called while the app is open.
    func begin(text: String) {
        guard #available(iOS 26, *), isWanted, !isActive, !isAsked else { return }
        if !isRegistered {
            isRegistered = BGTaskScheduler.shared.register(forTaskWithIdentifier: Self.identifier, using: .main) { task in
                MainActor.assumeIsolated { Self.shared.start(task) }
            }
            guard isRegistered else { return note("iOS didn't accept the name of the task") }
        }
        do {
            try BGTaskScheduler.shared.submit(BGContinuedProcessingTaskRequest(
                identifier: Self.identifier, title: "Making videos smaller", subtitle: text))
            isAsked = true
        } catch {
            note("iOS refused: \((error as NSError).domain) \((error as NSError).code)")
        }
    }

    @available(iOS 26, *)
    private func start(_ task: BGTask) {
        // It can take a moment, and the work may be over by then.
        guard isAsked, let task = task as? BGContinuedProcessingTask else { return task.setTaskCompleted(success: true) }
        isActive = true
        self.task = task
        task.progress.totalUnitCount = 1000
        task.expirationHandler = {
            DispatchQueue.main.async {
                MainActor.assumeIsolated {
                    let work = Self.shared
                    guard work.isActive else { return }
                    work.note("ended by iOS or on the Lock Screen")
                    work.onStop()
                    work.end(isDone: false)
                }
            }
        }
    }

    func show(_ progress: Double, text: String) {
        guard #available(iOS 26, *), isActive, let task = task as? BGContinuedProcessingTask else { return }
        task.progress.completedUnitCount = Int64(1000 * min(1, max(0, progress)))
        if task.subtitle != text { task.updateTitle(task.title, subtitle: text) }
    }

    func end(isDone: Bool = true) {
        // Not started yet, so there is nothing left to start.
        if isAsked, !isActive { BGTaskScheduler.shared.cancel(taskRequestWithIdentifier: Self.identifier) }
        isAsked = false
        guard isActive else { return }
        isActive = false
        if #available(iOS 26, *) { (task as? BGContinuedProcessingTask)?.setTaskCompleted(success: isDone) }
        task = nil
        if isDone, leftAt != nil { note("finished everything") }
    }

    // MARK: What happened

    func left(_ progress: Double) {
        leftAt = (Date(), progress)
        note("left at \(percent(progress)), \(isActive ? "iOS took over" : isAsked ? "iOS hasn't taken over yet" : "without help from iOS")")
    }

    func cameBack(_ progress: Double, isRunning: Bool) {
        guard let leftAt else { return }
        note("back after \(durationText(Date().timeIntervalSince(leftAt.time))) at \(isRunning ? percent(progress) : "the end or stopped")")
        self.leftAt = nil
    }

    private func percent(_ value: Double) -> String { value.formatted(.percent.precision(.fractionLength(0))) }

    /// Only the latest ones.
    func note(_ text: String) {
        let time = Date().formatted(date: .omitted, time: .standard)
        UserDefaults.standard.set((notes + ["\(time) \(text)"]).suffix(8).map { $0 }, forKey: Self.notesKey)
    }

    var notes: [String] { UserDefaults.standard.stringArray(forKey: Self.notesKey) ?? [] }
}
