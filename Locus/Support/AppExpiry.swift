import Foundation
import UserNotifications

/// Apps installed with a free Apple ID (iloader / SideStore) stop opening after 7 days.
/// This reads the real expiry date from the app's own signing profile and warns ahead of time.
enum AppExpiry {
    /// When this install stops opening. nil if there's no profile (e.g. App Store / simulator).
    static let date: Date? = readExpiry()

    static var secondsLeft: TimeInterval? {
        date.map { $0.timeIntervalSinceNow }
    }

    /// Whole days left, rounded down (0 = expires within 24 hours).
    static var daysLeft: Int? {
        secondsLeft.map { max(0, Int($0 / 86_400)) }
    }

    /// Show a warning in the app when 2 days or less remain.
    static var isExpiringSoon: Bool {
        guard let left = secondsLeft else { return false }
        return left < 2 * 86_400
    }

    /// "Expires in 3 days", "Expires tomorrow", "Expires in 5 hours".
    static var shortText: String? {
        guard let left = secondsLeft else { return nil }
        if left <= 0 { return "Expired" }
        let hours = Int(left / 3600)
        if hours < 24 { return hours <= 1 ? "Expires within the hour" : "Expires in \(hours) hours" }
        let days = Int(left / 86_400)
        return days == 1 ? "Expires tomorrow" : "Expires in \(days) days"
    }

    static var dateText: String? {
        guard let date else { return nil }
        let f = DateFormatter()
        f.dateStyle = .medium
        f.timeStyle = .short
        return f.string(from: date)
    }

    /// Expiry reminders were removed. Clears any that an earlier version scheduled.
    static func clearOldReminders() {
        UNUserNotificationCenter.current().removePendingNotificationRequests(
            withIdentifiers: ["expiry-2d", "expiry-1d", "expiry-3h"]
        )
    }

    /// embedded.mobileprovision is a signed (CMS) blob with a plain XML plist inside.
    private static func readExpiry() -> Date? {
        guard let url = Bundle.main.url(forResource: "embedded", withExtension: "mobileprovision"),
              let data = try? Data(contentsOf: url) else { return nil }
        let text = String(decoding: data, as: UTF8.self)
        guard let start = text.range(of: "<?xml"),
              let end = text.range(of: "</plist>", range: start.lowerBound..<text.endIndex) else { return nil }
        let xml = Data(text[start.lowerBound..<end.upperBound].utf8)
        guard let plist = try? PropertyListSerialization.propertyList(from: xml, format: nil) as? [String: Any] else { return nil }
        return plist["ExpirationDate"] as? Date
    }
}
