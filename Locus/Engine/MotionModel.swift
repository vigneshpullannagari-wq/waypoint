import CoreLocation
import Foundation

/// How busy the roads are. Changes signals, jams, slow stretches and pace — the
/// whole feel of a trip, not just top speed.
enum TrafficLevel: String, CaseIterable, Identifiable {
    case empty, light, normal, heavy

    var id: String { rawValue }

    var title: String {
        switch self {
        case .empty: return "Empty roads"
        case .light: return "Light"
        case .normal: return "Normal"
        case .heavy: return "Heavy"
        }
    }

    var detail: String {
        switch self {
        case .empty: return "Late night. Almost no signals, no jams."
        case .light: return "A few signals, the odd slow patch."
        case .normal: return "Everyday city traffic."
        case .heavy: return "Rush hour. Jams and long signals."
        }
    }

    var icon: String {
        switch self {
        case .empty: return "moon.stars.fill"
        case .light: return "car.fill"
        case .normal: return "car.2.fill"
        case .heavy: return "car.side.rear.and.collision.and.car.side.front"
        }
    }
}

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
    /// Can change mid-trip; takes effect from the next stretch.
    var traffic: TrafficLevel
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

    init(mode: TravelMode, traffic: TrafficLevel = .normal) {
        self.mode = mode
        self.traffic = traffic
        self.phase = mode == .drive ? .cruising : .walking
        startPhase(phase)
    }

    /// Expected travel time for a path: runs the model a few times quickly and averages.
    static func estimateDuration(of path: RoutePath, mode: TravelMode, base: Double, traffic: TrafficLevel = .normal, runs: Int = 5) -> TimeInterval {
        guard path.length > 1 else { return 0 }
        var total: TimeInterval = 0
        for _ in 0..<max(1, runs) {
            var model = MotionModel(mode: mode, traffic: traffic)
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

    /// Typical city average speed as a fraction of the base speed (from simulation).
    static func averageFraction(for mode: TravelMode, traffic: TrafficLevel = .normal) -> Double {
        if mode == .walk {
            switch traffic {
            case .empty: return 1.11
            case .light: return 1.02
            case .normal: return 0.97
            case .heavy: return 0.80
            }
        }
        switch traffic {
        case .empty: return 0.93
        case .light: return 0.72
        case .normal: return 0.53
        case .heavy: return 0.21
        }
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
        let t = traffic
        switch next {
        case .cruising:
            switch t {                                    // at 48 km/h base:
            case .empty: range = 0.95...1.4               // ~46–67 km/h
            case .light: range = 0.8...1.25               // ~38–60
            case .normal: range = 0.7...1.2               // ~34–58
            case .heavy: range = 0.5...0.9                // ~24–43
            }
            phaseLeft = t == .heavy ? .random(in: 15...50) : (t == .empty ? .random(in: 40...140) : .random(in: 20...90))
        case .openRoad:
            range = t == .heavy ? 1.2...1.8 : 1.45...2.5  // up to 120 (capped)
            phaseLeft = .random(in: 40...200)
        case .slowTraffic:
            switch t {
            case .empty: range = 0.45...0.65
            case .light: range = 0.35...0.6
            case .normal: range = 0.3...0.55              // ~15–26 km/h
            case .heavy: range = 0.18...0.42              // ~9–20 km/h
            }
            phaseLeft = t == .heavy ? .random(in: 30...120) : .random(in: 15...60)
        case .jam:
            range = 0.12...0.25                           // creeping ~6–12 km/h
            switch t {
            case .empty, .light: phaseLeft = .random(in: 20...60)
            case .normal: phaseLeft = .random(in: 25...120)
            case .heavy: phaseLeft = .random(in: 60...240)
            }
            stopGoMoving = false
            stopGoLeft = .random(in: 2...6)
        case .signal:
            range = 0...0
            switch t {
            case .empty: phaseLeft = .random(in: 10...30)
            case .light: phaseLeft = .random(in: 15...60)
            case .normal: phaseLeft = .random(in: 20...95)   // Indian signals can be long
            case .heavy: phaseLeft = .random(in: 45...150)
            }
        case .walking:
            switch t {
            case .empty: range = 0.95...1.3                // brisk
            case .light: range = 0.85...1.25
            case .normal: range = 0.8...1.2
            case .heavy: range = 0.7...1.05
            }
            phaseLeft = .random(in: 40...200)
        case .crowded:
            range = t == .heavy ? 0.45...0.7 : 0.55...0.8
            phaseLeft = t == .heavy ? .random(in: 30...90) : .random(in: 15...60)
        case .crossing:
            range = 0...0
            phaseLeft = t == .heavy ? .random(in: 10...40) : .random(in: 5...25)
        }
    }

    /// Picks one of `options` using the given weights (they needn't add to 1).
    private func pick(_ options: [(Phase, Double)]) -> Phase {
        let total = options.reduce(0) { $0 + $1.1 }
        var roll = Double.random(in: 0..<max(total, 0.0001))
        for (phase, weight) in options {
            if roll < weight { return phase }
            roll -= weight
        }
        return options.last?.0 ?? .cruising
    }

    private func nextPhase() -> Phase {
        let t = traffic
        let longStraight = straightAhead > 1200
        let openChance: Double = [TrafficLevel.empty: 0.85, .light: 0.75, .normal: 0.7, .heavy: 0.35][t] ?? 0.7
        switch phase {
        case .cruising, .slowTraffic:
            if longStraight && Double.random(in: 0..<1) < openChance { return .openRoad }
            // weights: keep moving, slow traffic, jam, signal
            let fromSlow = phase == .slowTraffic
            switch t {
            case .empty: return pick([(.cruising, fromSlow ? 0.85 : 0.80), (.slowTraffic, fromSlow ? 0.08 : 0.12), (.signal, 0.07)])
            case .light: return pick([(.cruising, fromSlow ? 0.65 : 0.62), (.slowTraffic, fromSlow ? 0.17 : 0.20), (.jam, 0.05), (.signal, 0.13)])
            case .normal: return pick([(.cruising, 0.45), (.slowTraffic, fromSlow ? 0.20 : 0.25), (.jam, fromSlow ? 0.20 : 0.12), (.signal, fromSlow ? 0.15 : 0.18)])
            case .heavy: return pick([(.cruising, 0.25), (.slowTraffic, fromSlow ? 0.30 : 0.33), (.jam, fromSlow ? 0.30 : 0.24), (.signal, 0.18)])
            }
        case .openRoad:
            if longStraight && Double.random(in: 0..<1) < openChance { return .openRoad }
            return t == .heavy ? pick([(.cruising, 0.5), (.slowTraffic, 0.5)]) : pick([(.cruising, 0.85), (.slowTraffic, 0.15)])
        case .jam:
            switch t {
            case .empty, .light: return .cruising
            case .normal: return pick([(.slowTraffic, 0.6), (.cruising, 0.4)])
            case .heavy: return pick([(.slowTraffic, 0.75), (.jam, 0.1), (.cruising, 0.15)])
            }
        case .signal:
            // Green: everyone pulls away, sometimes into a crowd.
            return t == .heavy ? pick([(.cruising, 0.45), (.slowTraffic, 0.55)]) : pick([(.cruising, 0.8), (.slowTraffic, 0.2)])
        case .walking:
            switch t {
            case .empty: return pick([(.walking, 0.9), (.crossing, 0.1)])
            case .light: return pick([(.walking, 0.78), (.crowded, 0.1), (.crossing, 0.12)])
            case .normal: return pick([(.walking, 0.70), (.crowded, 0.15), (.crossing, 0.15)])
            case .heavy: return pick([(.walking, 0.5), (.crowded, 0.3), (.crossing, 0.2)])
            }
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

    /// Sharpest bend (degrees) within `lookahead` metres ahead.
    ///
    /// Measured over 25 m stretches of road, not single points: Apple Maps draws curves
    /// and even junction turns as many tiny segments of a few degrees each, so looking at
    /// one point at a time misses almost every real bend.
    func turnAhead(at meters: CLLocationDistance, lookahead: CLLocationDistance = 35) -> Double {
        let span: CLLocationDistance = 25
        guard length > span * 2 else { return 0 }
        var sharpest = 0.0
        var d: CLLocationDistance = -span / 2      // include the bend we're in right now
        while d <= lookahead {
            let a = meters + d
            guard a + 2 * span <= length else { break }
            if a >= 0 {
                let p0 = coordinate(at: a), p1 = coordinate(at: a + span), p2 = coordinate(at: a + 2 * span)
                sharpest = max(sharpest, Self.angle(Self.bearing(p0, p1), Self.bearing(p1, p2)))
            }
            d += 10
        }
        return sharpest
    }

    /// Metres of road ahead that stay within `threshold` degrees of the current heading
    /// (stops counting at `limit`). A long curve counts as a bend even if every single
    /// segment of it is tiny.
    func straightAhead(at meters: CLLocationDistance, threshold: Double = 20, limit: CLLocationDistance = 2000) -> CLLocationDistance {
        let step: CLLocationDistance = 25
        guard meters + step < length else { return max(0, length - meters) }
        let heading = Self.bearing(coordinate(at: meters), coordinate(at: meters + step))
        var d = step
        while d < limit {
            let a = meters + d
            if a + step > length { return min(limit, max(0, length - meters)) }
            let h = Self.bearing(coordinate(at: a), coordinate(at: a + step))
            if Self.angle(heading, h) > threshold { return d }
            d += step
        }
        return limit
    }

    /// Smallest difference between two compass bearings, 0–180°.
    static func angle(_ h1: Double, _ h2: Double) -> Double {
        var change = abs(h2 - h1).truncatingRemainder(dividingBy: 360)
        if change > 180 { change = 360 - change }
        return change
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
