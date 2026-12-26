import CoreGraphics

/// Decides what a swipe means. All tuning values are here.
enum SwipeRule {
    /// Seconds of the release speed that count as extra distance, so a short flick is enough.
    static let projection: CGFloat = 0.15
    static let keepDistance: CGFloat = 90
    static let chuteDistance: CGFloat = 95
    /// A flick must have moved the card at least this far, so a twitch never counts.
    static let minimumTravel: CGFloat = 20
    /// UIKit needs about this much movement to tell a drag from a tap.
    static let recognition: CGFloat = 12
    /// How clearly one direction must win. Between the two, a diagonal drag means nothing,
    /// because an upward thumb swipe naturally bends to the side.
    static let dominance: CGFloat = 1.15
    /// A release moving back towards the middle faster than this means a change of mind.
    static let reversal: CGFloat = 100

    /// Which decision a position stands for. Left keeps, up queues.
    static func decision(at offset: CGPoint) -> Decision? {
        switch lean(of: offset) {
        case .keep where offset.x < -keepDistance: return .keep
        case .chute where offset.y < -chuteDistance: return .chute
        default: return nil
        }
    }

    /// Which decision a direction points to, however short the drag still is.
    static func lean(of offset: CGPoint) -> Decision? {
        if offset.x < 0, -offset.x > dominance * abs(offset.y) { return .keep }
        if offset.y < 0, -offset.y > dominance * abs(offset.x) { return .chute }
        return nil
    }

    static func decision(offset: CGPoint, velocity: CGPoint) -> Decision? {
        let end = CGPoint(x: offset.x + velocity.x * projection, y: offset.y + velocity.y * projection)
        guard let choice = decision(at: end) else { return nil }
        let travel = choice == .keep ? -offset.x : -offset.y
        let speed = choice == .keep ? -velocity.x : -velocity.y
        return travel > minimumTravel && speed > -reversal ? choice : nil
    }

    /// How much of the first reported movement was only needed to recognise the drag. If the iPhone was busy
    /// for a moment, that first report can already hold most of the swipe, and the rest of it has to count.
    static func start(of translation: CGPoint) -> CGPoint {
        let length = hypot(translation.x, translation.y)
        guard length > recognition else { return translation }
        return CGPoint(x: translation.x / length * recognition, y: translation.y / length * recognition)
    }

    /// Whether a drag starts out as "bring back the previous photo". Fixed for the whole drag,
    /// because an upward thumb swipe naturally bends sideways.
    static func startsGoingBack(_ direction: CGPoint) -> Bool {
        direction.x > 1.2 * abs(direction.y)
    }

    static func goesBack(travel: CGFloat, velocity: CGFloat, width: CGFloat) -> Bool {
        travel + velocity * projection > width * 0.3 && velocity > -reversal
    }
}
