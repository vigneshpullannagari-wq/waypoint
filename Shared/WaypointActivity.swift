import ActivityKit
import Foundation

/// Data shown on the Lock Screen / Dynamic Island while Waypoint is running.
/// Shared by the app (which starts and updates it) and the widget extension (which draws it).
struct WaypointActivityAttributes: ActivityAttributes {
    struct ContentState: Codable, Hashable {
        enum Phase: String, Codable, Hashable {
            case working, locked, connecting, reconnecting, waitingForData, problem
        }

        var phase: Phase
        /// "Banjara Hills", "To Charminar", or coordinates.
        var place: String
        /// Small second line: "Slow traffic", "Holding this spot", an error…
        var detail: String?
        /// "walk" / "drive" while a trip is playing, otherwise nil.
        var mode: String?
        var speedKmh: Int
        var progress: Double
        /// Expected arrival while travelling (nil when standing still or paused).
        var arrival: Date?
        var paused: Bool
        var locked: Bool

        var isTravelling: Bool { mode != nil }
    }

    var startedAt: Date
}
