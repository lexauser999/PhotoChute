import Foundation

/// Frames per second the way people say it. Files hold numbers such as 59.94 or 239.8.
func frameRateText(_ rate: Double) -> String? {
    guard rate.isFinite, rate >= 1 else { return nil }
    return "\(Int(rate.rounded())) fps"
}
