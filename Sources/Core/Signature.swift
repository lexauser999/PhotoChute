import Foundation

/// An app installed with a free Apple ID stops opening after 7 days. The file it was signed with tells when.
enum Signature {
    /// The file is a signed envelope with readable text inside.
    static func expires(in profile: Data) -> Date? {
        guard let start = profile.range(of: Data("<?xml".utf8)),
              let end = profile.range(of: Data("</plist>".utf8), in: start.lowerBound..<profile.endIndex),
              let list = try? PropertyListSerialization.propertyList(
                  from: profile.subdata(in: start.lowerBound..<end.upperBound), format: nil) as? [String: Any]
        else { return nil }
        return list["ExpirationDate"] as? Date
    }

    /// With a paid account it lasts a year, and nobody needs to hear about it until it gets close.
    static func isWorthTelling(_ expires: Date, now: Date) -> Bool { expires.timeIntervalSince(now) < 14 * 86_400 }

    /// A day before, and once more six hours before.
    static func reminders(before expires: Date, now: Date) -> [Date] {
        [24, 6].map { expires.addingTimeInterval(-Double($0) * 3600) }.filter { $0 > now }
    }
}
