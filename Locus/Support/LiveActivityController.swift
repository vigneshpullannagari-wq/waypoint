import ActivityKit
import Combine
import Foundation

/// Keeps a Live Activity on the Lock Screen / Dynamic Island in step with the spoof:
/// green while it's working, amber while connecting, red if it stops.
/// If the app is killed, the card goes grey ("Not responding") after about 90 s.
@MainActor
final class LiveActivityController {
    static let enabledKey = "waypoint.liveActivity"

    private typealias State = WaypointActivityAttributes.ContentState

    private weak var session: SpoofSession?
    private var activity: Activity<WaypointActivityAttributes>?
    private var bag = Set<AnyCancellable>()
    private var heartbeat: Timer?
    private var lastState: State?
    private var lastPush = Date.distantPast
    /// The user swiped the card away: don't bring it back until the next session.
    private var dismissedByUser = false

    /// How long the card counts as live without a fresh update.
    private let staleAfter: TimeInterval = 90

    init(session: SpoofSession) {
        self.session = session
        UserDefaults.standard.register(defaults: [Self.enabledKey: true])

        // Old cards from a previous run (app was killed) are wrong now — clear them.
        for old in Activity<WaypointActivityAttributes>.activities {
            Task { await old.end(nil, dismissalPolicy: .immediate) }
        }

        session.objectWillChange
            .throttle(for: .milliseconds(700), scheduler: DispatchQueue.main, latest: true)
            .sink { [weak self] _ in
                // objectWillChange fires before the value lands; read on the next turn.
                DispatchQueue.main.async { self?.refresh() }
            }
            .store(in: &bag)

        NotificationCenter.default.publisher(for: UserDefaults.didChangeNotification)
            .throttle(for: .seconds(1), scheduler: DispatchQueue.main, latest: true)
            .sink { [weak self] _ in self?.refresh() }
            .store(in: &bag)

        // Renew the "still alive" stamp while standing still.
        heartbeat = Timer.scheduledTimer(withTimeInterval: 30, repeats: true) { [weak self] _ in
            Task { @MainActor in self?.refresh(force: true) }
        }

        refresh()
    }

    // MARK: - Sync

    func refresh(force: Bool = false) {
        guard let session else { return }
        let enabled = UserDefaults.standard.bool(forKey: Self.enabledKey)
        let running = session.status != .idle || session.waitingForDataOff || session.routeActive

        guard running else {
            dismissedByUser = false
            end()
            return
        }
        guard enabled, ActivityAuthorizationInfo().areActivitiesEnabled else {
            end()
            return
        }

        if let current = activity, current.activityState == .dismissed || current.activityState == .ended {
            activity = nil
            dismissedByUser = true
        }
        guard !dismissedByUser else { return }

        let state = makeState(session)
        if activity == nil {
            start(state)
            return
        }

        let important = state.phase != lastState?.phase
            || state.place != lastState?.place
            || state.locked != lastState?.locked
            || state.paused != lastState?.paused
            || state.isTravelling != lastState?.isTravelling
        let due = Date().timeIntervalSince(lastPush) >= 2 && state != lastState
        if force || important || due {
            push(state)
        }
    }

    private func makeState(_ s: SpoofSession) -> State {
        let travelling = s.routeActive
        let phase: State.Phase
        if s.waitingForDataOff {
            phase = .waitingForData
        } else {
            switch s.status {
            case .connecting, .idle: phase = .connecting
            case .reconnecting: phase = .reconnecting
            case .dropped: phase = .problem
            case .active: phase = (s.isLocked && !travelling) ? .locked : .working
            }
        }

        let place = s.simulatedLabel
            ?? s.simulated.map(SpoofSession.coordinateLabel)
            ?? s.pin.map(SpoofSession.coordinateLabel)
            ?? "Waypoint"

        var detail: String?
        switch phase {
        case .waitingForData: detail = "Turn Mobile Data off for a moment so it can connect"
        case .problem:
            if case .dropped(let why) = s.status { detail = why } else { detail = "Open Waypoint to fix it" }
        case .connecting: detail = "Connecting to your iPhone…"
        case .reconnecting: detail = "Connection dropped, trying again…"
        case .locked: detail = s.dataCanComeBack ? "Holding this spot · Mobile Data can go back on" : "Holding this spot"
        case .working:
            if travelling {
                detail = s.motionLabel
            } else {
                detail = s.dataCanComeBack ? "Location set · Mobile Data can go back on" : "Location set"
            }
        }

        var arrival: Date?
        if travelling, !s.routePaused, phase == .working {
            let left = s.routeSecondsLeft
            // Round so the countdown doesn't jitter between updates.
            if left > 0 { arrival = Date(timeIntervalSinceReferenceDate: (Date().timeIntervalSinceReferenceDate + left).rounded()) }
        }

        return State(
            phase: phase,
            place: place,
            detail: detail,
            mode: travelling ? s.travelMode.rawValue : nil,
            speedKmh: travelling ? Int(s.liveSpeedKmh.rounded()) : 0,
            progress: (s.routeProgress * 100).rounded() / 100,
            arrival: arrival,
            paused: s.routePaused,
            locked: s.isLocked
        )
    }

    // MARK: - ActivityKit

    private func content(_ state: State) -> ActivityContent<State> {
        ActivityContent(state: state, staleDate: Date().addingTimeInterval(staleAfter))
    }

    private func start(_ state: State) {
        do {
            activity = try Activity.request(
                attributes: WaypointActivityAttributes(startedAt: Date()),
                content: content(state),
                pushType: nil
            )
            lastState = state
            lastPush = Date()
        } catch {
            // Live Activities off or unavailable — the app works the same without it.
            activity = nil
        }
    }

    private func push(_ state: State) {
        guard let activity else { return }
        lastState = state
        lastPush = Date()
        let c = content(state)
        Task { await activity.update(c) }
    }

    private func end() {
        guard let activity else { return }
        self.activity = nil
        lastState = nil
        Task { await activity.end(nil, dismissalPolicy: .immediate) }
    }
}
