import SwiftUI

/// Counts frames that came late while cards moved. There is no other way to measure it on a phone
/// that isn't connected to a Mac. Kept in memory only, and shown by holding the version in Insights.
@MainActor
final class FrameLog {
    static let shared = FrameLog()

    private struct Part {
        var frames = 0
        var late = 0
        var longest = 0.0

        var text: String {
            guard frames > 0 else { return "nothing yet" }
            return "\(late.formatted()) of \(frames.formatted()) late, longest \(Int((longest * 1000).rounded())) ms"
        }
    }

    private var drag = Part()
    private var flight = Part()
    private var last: (time: Double, next: Double)?
    private(set) var swipes = 0

    func begin() { last = nil }
    func countSwipe() { swipes += 1 }

    func step(_ link: CADisplayLink, isDragging: Bool) {
        defer { last = (link.timestamp, link.targetTimestamp) }
        guard let last else { return }
        let expected = last.next - last.time
        let gap = link.timestamp - last.time
        let part = isDragging ? \FrameLog.drag : \FrameLog.flight
        self[keyPath: part].frames += 1
        self[keyPath: part].longest = max(self[keyPath: part].longest, gap)
        if expected > 0, gap > expected * 1.5 { self[keyPath: part].late += 1 }
    }

    var report: String {
        let info = ProcessInfo.processInfo
        let isWarm = info.thermalState != .nominal
        return """
            \(swipes.formatted()) swipes since the app was opened
            Finger down: \(drag.text)
            After letting go: \(flight.text)
            Screen: up to \(UIScreen.main.maximumFramesPerSecond) frames per second
            Low Power Mode: \(info.isLowPowerModeEnabled ? "on" : "off")
            iPhone: \(isWarm ? "warm" : "cool")
            """
    }
}
