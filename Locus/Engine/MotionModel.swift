import CoreLocation
import Foundation

/// Realistic, always-changing speed for routes.
///
/// Driving is modelled on Indian city traffic: open stretches, slow traffic,
/// stop-and-go jams and long signals, with smooth acceleration and braking and
/// slowing for turns. Walking gets gentler pace changes, brief waits to cross
/// and crowded stretches. Call `step` about once a second.
struct MotionModel {
    enum Phase: Equatable {
        // Driving
        case cruising, openRoad, slowTraffic, jam, signal
        // Walking
        case walking, crowded, crossing
    }

    /// Hard ceiling for driving, whatever the speed setting: 120 km/h.
    static let maxDriveSpeed: Double = 120 / 3.6

    let mode: TravelMode
    private(set) var phase: Phase
    /// Current speed in metres per second.
    private(set) var speed: Double = 0
    /// True while the speed is being held down for a bend.
    private(set) var turning = false

    private var phaseLeft: TimeInterval = 0
    private var fraction: Double = 1        // target as a fraction of base speed
    private var stopGoLeft: TimeInterval = 0
    private var stopGoMoving = true
    private var clock: Double = Double.random(in: 0...100)
    /// Metres of straight road ahead, updated every step.
    private var straightAhead: Double = 0
    /// Range for the current stretch; the target drifts smoothly inside it.
    private var range: ClosedRange<Double> = 1...1
    /// Short sudden brake (bike / auto cutting in, pothole, speed breaker).
    private var brakeLeft: TimeInterval = 0
    private var brakeFactor: Double = 1

    init(mode: TravelMode) {
        self.mode = mode
        self.phase = mode == .drive ? .cruising : .walking
        startPhase(phase)
    }

    /// Expected travel time for a path: runs the model a few times quickly and averages.
    static func estimateDuration(of path: RoutePath, mode: TravelMode, base: Double, runs: Int = 5) -> TimeInterval {
        guard path.length > 1 else { return 0 }
        var total: TimeInterval = 0
        for _ in 0..<max(1, runs) {
            var model = MotionModel(mode: mode)
            var traveled = 0.0, t = 0.0
            let dt = 1.0
            while traveled < path.length && t < 12 * 3600 {
                let v = model.step(
                    dt: dt,
                    base: base,
                    turnDegrees: path.turnAhead(at: traveled, lookahead: model.lookahead),
                    straightAhead: mode == .drive ? path.straightAhead(at: traveled) : 0
                )
                traveled += v * dt
                t += dt
            }
            total += t
        }
        return total / Double(max(1, runs))
    }

    /// Typical average speed as a fraction of the base speed, for time estimates.
    static func averageFraction(for mode: TravelMode) -> Double {
        mode == .drive ? 0.55 : 0.97
    }

    var label: String {
        if turning && speed > 0.5 { return mode == .drive ? "Turning" : "Walking" }
        if brakeLeft > 0 && speed > 0.5 { return "Slowing down" }
        switch phase {
        case .cruising: return "Moving with traffic"
        case .openRoad: return "Open road"
        case .slowTraffic: return "Slow traffic"
        case .jam: return stopGoMoving ? "Stop-and-go traffic" : "Stuck in traffic"
        case .signal: return "Waiting at a signal"
        case .walking: return "Walking"
        case .crowded: return "Crowded stretch"
        case .crossing: return "Waiting to cross"
        }
    }

    /// Advance the model by `dt` seconds.
    /// - Parameters:
    ///   - base: the mode's base speed × the user's speed setting (m/s).
    ///   - turnDegrees: how sharply the road bends within braking distance (0 = straight).
    ///   - straightAhead: metres of road ahead with no real turn.
    /// - Returns: the speed to use for this tick (m/s, may be 0).
    mutating func step(dt: TimeInterval, base: Double, turnDegrees: Double, straightAhead: Double = 0) -> Double {
        clock += dt
        self.straightAhead = straightAhead
        phaseLeft -= dt
        // Fast stretch ends when a turn is coming up.
        if phase == .openRoad && straightAhead < 450 { phaseLeft = 0 }
        if phaseLeft <= 0 { startPhase(nextPhase()) }

        // Within a stretch, the target drifts smoothly and continuously (no steps):
        // it wanders away from the middle of the range and is gently pulled back,
        // like a driver easing on and off the accelerator.
        if range.lowerBound < range.upperBound {
            let mid = (range.lowerBound + range.upperBound) / 2
            let width = range.upperBound - range.lowerBound
            let pull = mode == .drive ? 0.06 : 0.03          // per second
            let wander = width * (mode == .drive ? 0.11 : 0.06)
            fraction += pull * (mid - fraction) * dt + wander * dt.squareRoot() * Self.gaussian()
            fraction = min(range.upperBound, max(range.lowerBound, fraction))
        }

        // Sudden brakes in moving traffic.
        if brakeLeft > 0 {
            brakeLeft -= dt
            if brakeLeft <= 0 { brakeFactor = 1 }
        } else if mode == .drive && (phase == .cruising || phase == .slowTraffic || phase == .openRoad) {
            // Now and then: about once every 1–2 minutes in town, rarely on open road.
            let chance = phase == .openRoad ? 0.004 : 0.012   // per second
            if Double.random(in: 0..<1) < chance * dt {
                brakeLeft = Double.random(in: 2...5)
                brakeFactor = Double.random(in: 0.45...0.8)
            }
        }

        var target = base * fraction * brakeFactor

        if phase == .jam {
            // Creep a few metres, stop, creep again.
            stopGoLeft -= dt
            if stopGoLeft <= 0 {
                stopGoMoving.toggle()
                stopGoLeft = stopGoMoving ? Double.random(in: 4...12) : Double.random(in: 3...15)
            }
            if !stopGoMoving { target = 0 }
        }

        // Bends: brake for anything sharper than a gentle curve.
        turning = false
        if mode == .drive && target > 0 {
            let limit: Double?
            switch turnDegrees {
            case 100...: limit = 3.0   // ~11 km/h: U-turns, hairpins
            case 55..<100: limit = 4.5  // ~16 km/h: normal junction turns
            case 25..<55: limit = 7.5   // ~27 km/h: bends
            default: limit = nil
            }
            if let limit, target > limit {
                target = limit
                turning = true
            }
        }

        // Never perfectly steady: two slow waves on top of the target.
        if target > 0 {
            let wobble = 1 + 0.02 * sin(clock * 0.09)
            target *= wobble
        }
        if mode == .drive { target = min(target, Self.maxDriveSpeed) }

        // Accelerate and brake like a real car / person (cars pull harder at low speed).
        let accel = mode == .drive
            ? 1.5 * (speed > 22 ? 0.45 : (speed > 14 ? 0.7 : 1))
            : 0.6
        let brake = mode == .drive ? 2.6 : 1.2
        if speed < target {
            speed = min(target, speed + accel * dt)
        } else {
            speed = max(target, speed - brake * dt)
        }
        if speed < 0.15 && target == 0 { speed = 0 }
        return speed
    }

    /// How far ahead to look for turns so there's room to brake from this speed.
    var lookahead: Double {
        max(35, speed * speed / (2 * 2.2) + 30)
    }

    /// Standard normal random number (Box–Muller).
    private static func gaussian() -> Double {
        let u1 = Double.random(in: Double.ulpOfOne..<1)
        let u2 = Double.random(in: 0..<1)
        return (-2 * log(u1)).squareRoot() * cos(2 * .pi * u2)
    }

    // MARK: - Phases

    private mutating func startPhase(_ next: Phase) {
        phase = next
        defer {
            fraction = range.lowerBound < range.upperBound ? Double.random(in: range) : range.lowerBound
        }
        switch next {
        case .cruising:
            range = 0.7...1.2                             // ~34–58 km/h at normal speed
            phaseLeft = Double.random(in: 20...80)
        case .openRoad:
            range = 1.45...2.5                            // ~70–120 km/h (capped at 120)
            phaseLeft = Double.random(in: 40...200)
        case .slowTraffic:
            range = 0.3...0.55                            // ~15–26 km/h
            phaseLeft = Double.random(in: 15...60)
        case .jam:
            range = 0.12...0.25                           // creeping ~6–12 km/h
            phaseLeft = Double.random(in: 25...120)
            stopGoMoving = false
            stopGoLeft = Double.random(in: 2...6)
        case .signal:
            range = 0...0
            phaseLeft = Double.random(in: 20...95)        // Indian signals can be long
        case .walking:
            range = 0.8...1.2
            phaseLeft = Double.random(in: 40...200)
        case .crowded:
            range = 0.55...0.8
            phaseLeft = Double.random(in: 15...60)
        case .crossing:
            range = 0...0
            phaseLeft = Double.random(in: 5...25)
        }
    }

    private func nextPhase() -> Phase {
        let roll = Double.random(in: 0..<1)
        switch phase {
        case .cruising:
            // Long straight road (highway / ORR / flyover): open up most of the time.
            if straightAhead > 1200 && roll < 0.7 { return .openRoad }
            if roll < 0.45 { return .cruising }
            if roll < 0.70 { return .slowTraffic }
            if roll < 0.82 { return .jam }
            return .signal
        case .openRoad:
            if straightAhead > 1200 && roll < 0.65 { return .openRoad }
            return roll < 0.85 ? .cruising : .slowTraffic
        case .slowTraffic:
            if roll < 0.45 { return .cruising }
            if roll < 0.65 { return .slowTraffic }
            if roll < 0.85 { return .jam }
            return .signal
        case .jam:
            return roll < 0.6 ? .slowTraffic : .cruising
        case .signal:
            // Green: everyone pulls away, sometimes into a crowd.
            return roll < 0.75 ? .cruising : .slowTraffic
        case .walking:
            if roll < 0.70 { return .walking }
            if roll < 0.85 { return .crowded }
            return .crossing
        case .crowded, .crossing:
            return .walking
        }
    }
}

// MARK: - Walking along a path

/// A route turned into distances, so we can ask "where am I after N metres?"
/// and "how sharp is the bend just ahead?".
struct RoutePath {
    let points: [CLLocationCoordinate2D]
    let cumulative: [CLLocationDistance]

    var length: CLLocationDistance { cumulative.last ?? 0 }

    init(_ points: [CLLocationCoordinate2D]) {
        self.points = points
        var sums: [CLLocationDistance] = [0]
        for (a, b) in zip(points, points.dropFirst()) {
            sums.append(sums[sums.count - 1] + Self.distance(a, b))
        }
        cumulative = sums
    }

    func coordinate(at meters: CLLocationDistance) -> CLLocationCoordinate2D {
        guard points.count > 1 else { return points.first ?? CLLocationCoordinate2D() }
        let d = min(max(0, meters), length)
        let i = segmentIndex(at: d)
        let segLength = cumulative[i + 1] - cumulative[i]
        let t = segLength > 0 ? (d - cumulative[i]) / segLength : 0
        let a = points[i], b = points[i + 1]
        return CLLocationCoordinate2D(
            latitude: a.latitude + (b.latitude - a.latitude) * t,
            longitude: a.longitude + (b.longitude - a.longitude) * t
        )
    }

    /// Sharpest direction change (degrees) within `lookahead` metres ahead.
    func turnAhead(at meters: CLLocationDistance, lookahead: CLLocationDistance = 35) -> Double {
        guard points.count > 2 else { return 0 }
        var i = segmentIndex(at: meters)
        var sharpest = 0.0
        while i + 2 < points.count && cumulative[i + 1] - meters <= lookahead {
            let h1 = Self.bearing(points[i], points[i + 1])
            let h2 = Self.bearing(points[i + 1], points[i + 2])
            var change = abs(h2 - h1).truncatingRemainder(dividingBy: 360)
            if change > 180 { change = 360 - change }
            // Ignore tiny zig-zags from very short road-geometry segments.
            if cumulative[i + 2] - cumulative[i + 1] > 2 { sharpest = max(sharpest, change) }
            i += 1
        }
        return sharpest
    }

    /// Metres of road ahead before the next turn sharper than `threshold` degrees
    /// (stops counting at `limit`).
    func straightAhead(at meters: CLLocationDistance, threshold: Double = 30, limit: CLLocationDistance = 2000) -> CLLocationDistance {
        guard points.count > 2 else { return max(0, length - meters) }
        var i = segmentIndex(at: meters)
        while i + 2 < points.count {
            let ahead = cumulative[i + 1] - meters
            if ahead >= limit { return limit }
            var change = abs(Self.bearing(points[i + 1], points[i + 2]) - Self.bearing(points[i], points[i + 1]))
                .truncatingRemainder(dividingBy: 360)
            if change > 180 { change = 360 - change }
            if change > threshold && cumulative[i + 2] - cumulative[i + 1] > 2 { return max(0, ahead) }
            i += 1
        }
        return min(limit, max(0, length - meters))
    }

    private func segmentIndex(at meters: CLLocationDistance) -> Int {
        // Binary search for the segment containing `meters`.
        var lo = 0, hi = cumulative.count - 2
        while lo < hi {
            let mid = (lo + hi + 1) / 2
            if cumulative[mid] <= meters { lo = mid } else { hi = mid - 1 }
        }
        return max(0, min(lo, points.count - 2))
    }

    static func distance(_ a: CLLocationCoordinate2D, _ b: CLLocationCoordinate2D) -> CLLocationDistance {
        // Equirectangular is plenty accurate for metres-scale route steps.
        let r = 6_371_000.0
        let lat1 = a.latitude * .pi / 180, lat2 = b.latitude * .pi / 180
        let x = (b.longitude - a.longitude) * .pi / 180 * cos((lat1 + lat2) / 2)
        let y = lat2 - lat1
        return sqrt(x * x + y * y) * r
    }

    static func bearing(_ a: CLLocationCoordinate2D, _ b: CLLocationCoordinate2D) -> Double {
        let lat1 = a.latitude * .pi / 180, lat2 = b.latitude * .pi / 180
        let dLon = (b.longitude - a.longitude) * .pi / 180
        let y = sin(dLon) * cos(lat2)
        let x = cos(lat1) * sin(lat2) - sin(lat1) * cos(lat2) * cos(dLon)
        let deg = atan2(y, x) * 180 / .pi
        return deg < 0 ? deg + 360 : deg
    }
}
