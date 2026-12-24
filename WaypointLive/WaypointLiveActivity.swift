import ActivityKit
import SwiftUI
import WidgetKit

@main
struct WaypointLiveBundle: WidgetBundle {
    var body: some Widget {
        WaypointLiveActivity()
    }
}

private typealias LiveState = WaypointActivityAttributes.ContentState

// MARK: - Look

private enum Look {
    static let green = Color(red: 0.20, green: 0.78, blue: 0.35)
    static let teal = Color(red: 0.35, green: 0.78, blue: 0.72)
    static let amber = Color(red: 1.00, green: 0.70, blue: 0.20)
    static let red = Color(red: 1.00, green: 0.30, blue: 0.27)

    static func color(_ s: LiveState, stale: Bool) -> Color {
        if stale { return .gray }
        switch s.phase {
        case .working: return green
        case .locked: return teal
        case .connecting, .reconnecting, .waitingForData: return amber
        case .problem: return red
        }
    }

    static func title(_ s: LiveState, stale: Bool) -> String {
        if stale { return "Not responding" }
        switch s.phase {
        case .working: return s.paused ? "Paused" : (s.isTravelling ? (s.mode == "walk" ? "Walking" : "Driving") : "Working")
        case .locked: return "Locked"
        case .connecting: return "Connecting…"
        case .reconnecting: return "Reconnecting…"
        case .waitingForData: return "Waiting"
        case .problem: return "Stopped working"
        }
    }

    static func icon(_ s: LiveState, stale: Bool) -> String {
        if stale { return "questionmark.circle.fill" }
        switch s.phase {
        case .problem: return "exclamationmark.triangle.fill"
        case .connecting, .reconnecting: return "arrow.triangle.2.circlepath"
        case .waitingForData: return "antenna.radiowaves.left.and.right.slash"
        case .locked: return "lock.fill"
        case .working:
            if s.isTravelling { return s.mode == "walk" ? "figure.walk" : "car.fill" }
            return "location.fill"
        }
    }

    static func detail(_ s: LiveState, stale: Bool) -> String? {
        if stale { return "Open Waypoint to check it's still running" }
        return s.detail
    }
}

// MARK: - Widget

struct WaypointLiveActivity: Widget {
    var body: some WidgetConfiguration {
        ActivityConfiguration(for: WaypointActivityAttributes.self) { context in
            LockScreenView(state: context.state, stale: context.isStale)
                .activityBackgroundTint(Color.black.opacity(0.55))
                .activitySystemActionForegroundColor(.white)
        } dynamicIsland: { context in
            let s = context.state
            let stale = context.isStale
            let tint = Look.color(s, stale: stale)
            return DynamicIsland {
                DynamicIslandExpandedRegion(.leading) {
                    Label(Look.title(s, stale: stale), systemImage: Look.icon(s, stale: stale))
                        .font(.subheadline.weight(.semibold))
                        .foregroundStyle(tint)
                        .lineLimit(1)
                }
                DynamicIslandExpandedRegion(.trailing) {
                    if s.isTravelling && !stale {
                        SpeedText(kmh: s.speedKmh, big: false)
                    } else if s.locked {
                        Image(systemName: "lock.fill").foregroundStyle(Look.teal)
                    }
                }
                DynamicIslandExpandedRegion(.bottom) {
                    VStack(alignment: .leading, spacing: 6) {
                        Text(s.place)
                            .font(.headline)
                            .lineLimit(1)
                        if s.isTravelling && !stale {
                            TripBar(state: s, tint: tint)
                        } else if let d = Look.detail(s, stale: stale) {
                            Text(d).font(.caption).foregroundStyle(.secondary).lineLimit(2)
                        }
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                }
            } compactLeading: {
                Image(systemName: Look.icon(s, stale: stale))
                    .foregroundStyle(tint)
            } compactTrailing: {
                if s.isTravelling && !stale && !s.paused {
                    Text("\(s.speedKmh)")
                        .font(.caption.weight(.semibold).monospacedDigit())
                        .foregroundStyle(tint)
                } else {
                    Circle().fill(tint).frame(width: 8, height: 8)
                }
            } minimal: {
                Image(systemName: Look.icon(s, stale: stale))
                    .foregroundStyle(tint)
            }
            .keylineTint(tint)
        }
    }
}

// MARK: - Lock Screen card

private struct LockScreenView: View {
    let state: LiveState
    let stale: Bool

    var body: some View {
        let tint = Look.color(state, stale: stale)
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 8) {
                Circle().fill(tint).frame(width: 9, height: 9)
                Text("Waypoint · \(Look.title(state, stale: stale))")
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(tint)
                Spacer(minLength: 4)
                if state.locked && !stale {
                    Image(systemName: "lock.fill")
                        .font(.footnote.weight(.semibold))
                        .foregroundStyle(Look.teal)
                }
            }

            HStack(alignment: .firstTextBaseline) {
                Text(state.place)
                    .font(.title3.weight(.semibold))
                    .foregroundStyle(.white)
                    .lineLimit(1)
                Spacer(minLength: 8)
                if state.isTravelling && !stale {
                    SpeedText(kmh: state.speedKmh, big: true)
                }
            }

            if state.isTravelling && !stale {
                TripBar(state: state, tint: tint)
            } else if let d = Look.detail(state, stale: stale) {
                Text(d)
                    .font(.footnote)
                    .foregroundStyle(.white.opacity(0.7))
                    .lineLimit(2)
            }
        }
        .padding(16)
    }
}

private struct SpeedText: View {
    let kmh: Int
    let big: Bool

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 2) {
            Text("\(kmh)")
                .font(big ? .title2.weight(.bold).monospacedDigit() : .headline.monospacedDigit())
                .foregroundStyle(.white)
            Text("km/h")
                .font(.caption2.weight(.medium))
                .foregroundStyle(.white.opacity(0.6))
        }
    }
}

private struct TripBar: View {
    let state: LiveState
    let tint: Color

    var body: some View {
        VStack(alignment: .leading, spacing: 5) {
            ProgressView(value: min(1, max(0, state.progress)))
                .tint(tint)
            HStack(spacing: 4) {
                if let label = state.detail {
                    Text(label)
                }
                if state.paused {
                    Text("· paused")
                } else if let arrival = state.arrival, arrival > Date() {
                    if state.detail != nil { Text("·") }
                    Text(timerInterval: Date()...arrival, countsDown: true)
                        .monospacedDigit()
                    Text("left · arrives")
                    Text(arrival, style: .time)
                }
                Spacer(minLength: 0)
            }
            .font(.caption)
            .foregroundStyle(.white.opacity(0.7))
            .lineLimit(1)
        }
    }
}
