import CoreLocation
import Foundation
import MapKit
import Network
import UIKit
import UserNotifications

enum TravelMode: String, CaseIterable, Identifiable {
    case walk, drive

    var id: String { rawValue }

    var title: String {
        switch self {
        case .walk: return "Walk"
        case .drive: return "Drive"
        }
    }

    var icon: String {
        switch self {
        case .walk: return "figure.walk"
        case .drive: return "car.fill"
        }
    }

    /// Base meters per second before natural variation.
    var baseSpeed: CLLocationSpeed {
        switch self {
        case .walk: return 1.4
        case .drive: return 13.4
        }
    }

    var mkTransportType: MKDirectionsTransportType {
        switch self {
        case .walk: return .walking
        case .drive: return .automobile
        }
    }
}

enum SpoofStatus: Equatable {
    case idle
    case connecting
    case active
    case reconnecting
    case dropped(String)

    var label: String {
        switch self {
        case .idle: return "Not Spoofing"
        case .connecting: return "Starting…"
        case .active: return "Spoofing"
        case .reconnecting: return "Reconnecting…"
        case .dropped: return "Interrupted"
        }
    }

    var isDropped: Bool {
        if case .dropped = self { return true }
        return false
    }
}

@MainActor
final class SpoofSession: ObservableObject {
    @Published var status: SpoofStatus = .idle
    @Published var pin: CLLocationCoordinate2D?
    @Published var simulated: CLLocationCoordinate2D?
    /// Human name for the spoofed spot (search result / favorite), if known.
    @Published var simulatedLabel: String?
    @Published var travelMode: TravelMode = .walk
    @Published var mapStyleIndex: Int = 0
    @Published var lastError: String?
    @Published var isBusy = false

    // Route playback
    @Published private(set) var routeActive = false
    @Published var routePaused = false
    @Published private(set) var routeProgress: Double = 0
    @Published private(set) var routeTotalMeters: CLLocationDistance = 0
    /// Live speed while following a route (km/h), from the traffic model.
    @Published private(set) var liveSpeedKmh: Double = 0
    /// What the traffic model is doing: "Slow traffic", "Waiting at a signal", …
    @Published private(set) var motionLabel: String?

    /// 0.5× … 3× on top of the travel mode's base speed (routes).
    /// Retired: was a top-speed multiplier that didn't change traffic. Always 1 now.
    @Published var speedFactor: Double = 1

    /// How busy the roads are: changes signals, jams, slow stretches and pace.
    @Published var trafficLevel: TrafficLevel {
        didSet {
            UserDefaults.standard.set(trafficLevel.rawValue, forKey: "waypoint.traffic")
            routeExpectedSeconds = 0   // re-estimate time left with the new traffic
        }
    }

    /// Small random wobble (a few metres) while standing still, like a real GPS fix.
    @Published var naturalDrift: Bool {
        didSet { UserDefaults.standard.set(naturalDrift, forKey: driftKey) }
    }

    /// Locked: the spot can't be moved (map taps, routes, drift) and is
    /// put back automatically when the app is opened again.
    @Published private(set) var isLocked = false


    // Mobile data: the first connection can't be made over cellular (Apple limit),
    // so we wait for Mobile Data to be switched off, connect, then say it can go back on.
    @Published private(set) var cellularOnly = false
    @Published private(set) var waitingForDataOff = false
    @Published var dataCanComeBack = false
    private var pendingStart: (() -> Void)?
    private var startedViaDataOff = false
    private weak var lastPairing: PairingStore?
    private let pathMonitor = NWPathMonitor()

    @Published var favorites: [SavedPlace] = []
    @Published var recents: [SavedPlace] = []

    private var resendTimer: Timer?
    private var healthTimer: Timer?
    private var routeTask: Task<Void, Never>?
    private var routeID = 0
    /// Bumped by `stop`, so a connect that finishes afterwards is undone instead of shown.
    private var generation = 0
    private var backgroundTask = UIBackgroundTaskIdentifier.invalid
    private var isRestoring = false
    private let locationKeeper = BackgroundKeepAlive()

    private let favoritesKey = "locus.favorites"
    private let recentsKey = "locus.recents"
    private let driftKey = "waypoint.naturalDrift"
    private let lockKey = "waypoint.lockedPlace"

    init() {
        trafficLevel = TrafficLevel(rawValue: UserDefaults.standard.string(forKey: "waypoint.traffic") ?? "") ?? .normal
        naturalDrift = UserDefaults.standard.bool(forKey: "waypoint.naturalDrift")
        favorites = SavedPlace.load(key: favoritesKey)
        recents = SavedPlace.load(key: recentsKey)
        startPathMonitor()
    }

    // MARK: - Network (Wi‑Fi vs mobile data)

    private func startPathMonitor() {
        pathMonitor.pathUpdateHandler = { [weak self] path in
            let interfaces = path.availableInterfaces.map(\.type)
            let hasWiFi = interfaces.contains(.wifi) || interfaces.contains(.wiredEthernet)
            let hasCellular = interfaces.contains(.cellular)
            let onlyCellular = path.status == .satisfied && hasCellular && !hasWiFi
            Task { @MainActor in self?.networkChanged(cellularOnly: onlyCellular) }
        }
        pathMonitor.start(queue: DispatchQueue(label: "waypoint.network"))
    }

    private func networkChanged(cellularOnly value: Bool) {
        let changed = value != cellularOnly
        cellularOnly = value
        guard changed else { return }
        if value {
            // Mobile data is back on: the running spoof keeps going.
            dataCanComeBack = false
            return
        }
        // Mobile data just went off (or Wi‑Fi appeared).
        if waitingForDataOff, let action = pendingStart {
            pendingStart = nil
            waitingForDataOff = false
            startedViaDataOff = true
            Task {
                // Give iOS a moment to settle its routes before connecting.
                try? await Task.sleep(nanoseconds: 800_000_000)
                action()
            }
        } else if status.isDropped, let sim = simulated, let pairing = lastPairing {
            startedViaDataOff = true
            status = .reconnecting
            Task { await apply(sim, pairing: pairing, markRecent: false, showBusy: false) }
        }
    }

    /// The first connection can't go over mobile data. If that's the situation, park
    /// the action until Mobile Data is turned off and return true.
    private func deferIfOnlyMobileData(_ action: @escaping () -> Void) -> Bool {
        guard cellularOnly, !LocationEngine.isSessionActive else { return false }
        pendingStart = action
        waitingForDataOff = true
        UINotificationFeedbackGenerator().notificationOccurred(.warning)
        return true
    }

    func cancelWaitingForDataOff() {
        pendingStart = nil
        waitingForDataOff = false
        startedViaDataOff = false
    }

    var isSpoofing: Bool {
        if case .active = status { return true }
        if case .reconnecting = status { return true }
        return false
    }

    /// Current movement speed in km/h (mode × speed factor), for display.
    var currentSpeedKmh: Double {
        travelMode.baseSpeed * speedFactor * 3.6
    }

    /// Metres left on the playing route.
    var routeRemainingMeters: CLLocationDistance {
        max(0, routeTotalMeters * (1 - routeProgress))
    }

    /// Typical average speed (m/s) for time estimates, including traffic and stops.
    func averageSpeed(for mode: TravelMode) -> Double {
        max(0.1, mode.baseSpeed * MotionModel.averageFraction(for: mode, traffic: trafficLevel))
    }

    /// Expected duration of the playing route (simulated with the traffic model at start).
    private var routeExpectedSeconds: TimeInterval = 0

    /// Time left on the playing route, allowing for traffic and fast roads.
    var routeSecondsLeft: TimeInterval {
        if routeExpectedSeconds > 0 { return routeExpectedSeconds * max(0, 1 - routeProgress) }
        return routeRemainingMeters / averageSpeed(for: travelMode)
    }

    // MARK: - Teleport / stop

    func teleport(to coordinate: CLLocationCoordinate2D, name: String? = nil, pairing: PairingStore) {
        guard pairing.hasPairingFile else {
            lastError = "Pair this iPhone in Settings first."
            return
        }
        guard !isLocked else {
            lastError = "Your location is locked. Tap the lock to unlock it first."
            return
        }
        if deferIfOnlyMobileData({ [weak self] in self?.teleport(to: coordinate, name: name, pairing: pairing) }) {
            pin = coordinate
            return
        }
        cancelRoute()
        pin = coordinate
        let trimmed = name?.trimmingCharacters(in: .whitespacesAndNewlines)
        let label = (trimmed?.isEmpty ?? true) ? nil : trimmed
        Task {
            let ok = await apply(coordinate, pairing: pairing, markRecent: label == nil)
            if ok {
                simulatedLabel = label
                if let label { pushNamedRecent(name: label, coordinate: coordinate) }
                UINotificationFeedbackGenerator().notificationOccurred(.success)
            }
        }
    }

    func stop(pairing: PairingStore) {
        generation += 1
        unlock()
        cancelWaitingForDataOff()
        dataCanComeBack = false
        cancelRoute()
        stopResend()
        stopHealth()
        isBusy = true
        Task {
            let result = await Task.detached(priority: .userInitiated) {
                LocationEngine.clear()
            }.value
            isBusy = false
            switch result {
            case .success:
                finishStopped()
            case .failure(let error):
                if simulated == nil || status.isDropped {
                    // Nothing was live (e.g. the tunnel already dropped) — just reset.
                    finishStopped()
                } else {
                    lastError = error.localizedDescription
                    status = .dropped(error.localizedDescription)
                    postDropNotification(error.localizedDescription)
                }
            }
        }
    }

    private func finishStopped() {
        simulated = nil
        simulatedLabel = nil
        status = .idle
        endBackground()
        // Keep location updates running so the map puck / locate button
        // can return to the real GPS fix (not the leftover pin).
        locationKeeper.start()
    }

    /// Best-known real device coordinate (not the teleport pin).
    var realCoordinate: CLLocationCoordinate2D? {
        locationKeeper.lastKnownCoordinate
    }

    /// Start lightweight GPS updates for the map puck / locate button.
    func startLocationUpdates() {
        locationKeeper.start()
    }

    // MARK: - Routes

    /// Walks the path at the current travel mode × speed factor. `loop` goes back and forth
    /// (or round and round when the path ends where it starts) until stopped.
    func followRoute(_ coordinates: [CLLocationCoordinate2D], loop: Bool, pairing: PairingStore) {
        guard pairing.hasPairingFile else {
            lastError = "Pair this iPhone in Settings first."
            return
        }
        guard !isLocked else {
            lastError = "Your location is locked. Tap the lock to unlock it first."
            return
        }
        guard coordinates.count >= 2 else {
            lastError = "Build or draw a route first."
            return
        }
        if deferIfOnlyMobileData({ [weak self] in self?.followRoute(coordinates, loop: loop, pairing: pairing) }) {
            return
        }
        cancelRoute()
        routeID += 1
        let myID = routeID
        let total = Self.length(of: coordinates)
        routeTotalMeters = total
        routeExpectedSeconds = 0
        let estimateMode = travelMode
        let estimateBase = travelMode.baseSpeed
        let estimateTraffic = trafficLevel
        Task { [weak self] in
            let seconds = await Task.detached(priority: .utility) {
                MotionModel.estimateDuration(of: RoutePath(coordinates), mode: estimateMode, base: estimateBase, traffic: estimateTraffic)
            }.value
            guard let self, self.routeID == myID else { return }
            self.routeExpectedSeconds = seconds
        }
        routeProgress = 0
        routePaused = false
        routeActive = true
        simulatedLabel = nil

        // Created on the main actor, so the body runs there too: reading
        // speed / pause state live means changes apply mid-route.
        // Moves once a second at a speed from the traffic model, so it speeds up,
        // slows down, stops at signals and brakes for turns on its own.
        routeTask = Task { [weak self] in
            var points = coordinates
            let isClosed = Self.distance(coordinates[0], coordinates[coordinates.count - 1]) < 30
            let tick: TimeInterval = 1.0
            repeat {
                guard let self else { return }
                let path = RoutePath(points)
                let length = path.length
                var model = MotionModel(mode: self.travelMode, traffic: self.trafficLevel)
                var traveled: CLLocationDistance = 0
                var lastTick = Date()
                var lastSent = Date()
                var lastLockSave = Date.distantPast
                await self.apply(points[0], pairing: pairing, markRecent: false, showBusy: false)

                while traveled < length && !Task.isCancelled {
                    try? await Task.sleep(nanoseconds: UInt64(tick * 1_000_000_000))
                    if Task.isCancelled { break }
                    let now = Date()
                    let dt = min(3, now.timeIntervalSince(lastTick))
                    lastTick = now

                    if self.routePaused {
                        self.liveSpeedKmh = 0
                        self.motionLabel = "Paused"
                        continue
                    }

                    let base = self.travelMode.baseSpeed
                    model.traffic = self.trafficLevel   // change it mid-trip and it applies from the next stretch
                    let speed = model.step(
                        dt: dt,
                        base: base,
                        turnDegrees: path.turnAhead(at: traveled, lookahead: model.lookahead),
                        straightAhead: self.travelMode == .drive ? path.straightAhead(at: traveled) : 0
                    )
                    if self.routeID == myID {
                        self.liveSpeedKmh = speed * 3.6
                        self.motionLabel = model.label
                    }

                    if speed < 0.05 {
                        // Standing still (signal, jam): keep the fix fresh now and then.
                        if now.timeIntervalSince(lastSent) > 4 {
                            await self.apply(path.coordinate(at: traveled), pairing: pairing, markRecent: false, showBusy: false)
                            lastSent = Date()
                        }
                        continue
                    }

                    traveled = min(length, traveled + speed * dt)
                    let here = path.coordinate(at: traveled)
                    await self.apply(here, pairing: pairing, markRecent: false, showBusy: false)
                    lastSent = Date()
                    if self.isLocked && now.timeIntervalSince(lastLockSave) > 10 {
                        self.saveLockedSpot(here)
                        lastLockSave = now
                    }
                    if self.routeID == myID {
                        self.routeProgress = length > 0 ? min(1, traveled / length) : 1
                    }
                }
                if loop && !isClosed { points.reverse() }
            } while loop && !Task.isCancelled

            guard let self, self.routeID == myID else { return }
            self.routeActive = false
            self.routePaused = false
            self.liveSpeedKmh = 0
            self.motionLabel = nil
            if !Task.isCancelled { self.routeProgress = 1 }
            // Arrived while locked: stay locked at the destination.
            if self.isLocked, let sim = self.simulated { self.saveLockedSpot(sim) }
        }
    }

    func toggleRoutePause() {
        guard routeActive else { return }
        routePaused.toggle()
    }

    func cancelRoute() {
        routeTask?.cancel()
        routeTask = nil
        routeID += 1
        routeActive = false
        routePaused = false
        routeProgress = 0
        liveSpeedKmh = 0
        motionLabel = nil
    }

    static func length(of path: [CLLocationCoordinate2D]) -> CLLocationDistance {
        zip(path, path.dropFirst()).reduce(0) { $0 + distance($1.0, $1.1) }
    }

    static func distance(_ a: CLLocationCoordinate2D, _ b: CLLocationCoordinate2D) -> CLLocationDistance {
        CLLocation(latitude: a.latitude, longitude: a.longitude)
            .distance(from: CLLocation(latitude: b.latitude, longitude: b.longitude))
    }

    // MARK: - Lock

    func lock() {
        guard isSpoofing, let sim = simulated else {
            lastError = "Teleport somewhere first, then lock it."
            return
        }
        // A trip in progress keeps going; the lock just stops anything else moving you.
        isLocked = true
        saveLockedSpot(sim)
        UINotificationFeedbackGenerator().notificationOccurred(.success)
    }

    /// Remember where to put you back if the connection drops while locked.
    private func saveLockedSpot(_ coordinate: CLLocationCoordinate2D) {
        let place = SavedPlace(
            name: simulatedLabel ?? Self.coordinateLabel(coordinate),
            latitude: coordinate.latitude,
            longitude: coordinate.longitude
        )
        SavedPlace.save([place], key: lockKey)
    }

    func unlock() {
        isLocked = false
        UserDefaults.standard.removeObject(forKey: lockKey)
    }

    /// Called when the app opens / comes to the front. If a spot was locked and the
    /// spoof isn't running (app was closed, tunnel dropped), put it back.
    func restoreLockIfNeeded(pairing: PairingStore) {
        guard !isRestoring,
              pairing.hasPairingFile,
              let place = SavedPlace.load(key: lockKey).first else { return }
        if isSpoofing, let sim = simulated, Self.distance(sim, place.coordinate) < 3 {
            isLocked = true
            return
        }
        guard status == .idle || status.isDropped else { return }
        if deferIfOnlyMobileData({ [weak self] in self?.restoreLockIfNeeded(pairing: pairing) }) {
            return
        }
        isRestoring = true
        Task {
            let ok = await apply(place.coordinate, pairing: pairing, markRecent: false)
            isRestoring = false
            if ok {
                isLocked = true
                simulatedLabel = place.name
            } else {
                lastError = "Couldn’t put back your locked location. Connect LocalDevVPN, then open Waypoint again. (Tap Stop to forget the lock.)"
            }
        }
    }

    // MARK: - Favorites & recents

    func isFavorite(_ coordinate: CLLocationCoordinate2D) -> Bool {
        favorites.contains { abs($0.latitude - coordinate.latitude) < 0.00015 && abs($0.longitude - coordinate.longitude) < 0.00015 }
    }

    /// Star / un-star a spot. Returns true when it is now a favorite.
    @discardableResult
    func toggleFavorite(name: String, coordinate: CLLocationCoordinate2D) -> Bool {
        if isFavorite(coordinate) {
            favorites.removeAll { abs($0.latitude - coordinate.latitude) < 0.00015 && abs($0.longitude - coordinate.longitude) < 0.00015 }
            SavedPlace.save(favorites, key: favoritesKey)
            return false
        }
        addFavorite(name: name, coordinate: coordinate)
        return true
    }

    func addFavorite(name: String, coordinate: CLLocationCoordinate2D) {
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        let place = SavedPlace(
            name: trimmed.isEmpty ? Self.coordinateLabel(coordinate) : trimmed,
            latitude: coordinate.latitude,
            longitude: coordinate.longitude
        )
        // Don't let a generic star overwrite a named favorite for the same spot.
        if let existing = favorites.first(where: { $0.id == place.id }),
           Self.isGenericFavoriteName(place.name),
           !Self.isGenericFavoriteName(existing.name) {
            return
        }
        favorites.removeAll { $0.id == place.id }
        favorites.insert(place, at: 0)
        SavedPlace.save(favorites, key: favoritesKey)
    }

    func renameFavorite(_ place: SavedPlace, to name: String) {
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty,
              let index = favorites.firstIndex(where: { $0.id == place.id }) else { return }
        favorites[index].name = trimmed
        SavedPlace.save(favorites, key: favoritesKey)
    }

    func removeFavorite(_ place: SavedPlace) {
        favorites.removeAll { $0.id == place.id }
        SavedPlace.save(favorites, key: favoritesKey)
    }

    func removeRecent(_ place: SavedPlace) {
        recents.removeAll { $0.id == place.id }
        SavedPlace.save(recents, key: recentsKey)
    }

    func clearRecents() {
        recents.removeAll()
        SavedPlace.save(recents, key: recentsKey)
    }

    /// Best display name for starring the current pin (search title, matching recent, etc.).
    func suggestedFavoriteName(for coordinate: CLLocationCoordinate2D, fallback: String? = nil) -> String {
        if let fallback, !fallback.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            return fallback.trimmingCharacters(in: .whitespacesAndNewlines)
        }
        if let favorite = favorites.first(where: { $0.id == SavedPlace(name: "", latitude: coordinate.latitude, longitude: coordinate.longitude).id }),
           !Self.isGenericFavoriteName(favorite.name) {
            return favorite.name
        }
        if let recent = recents.first(where: {
            abs($0.latitude - coordinate.latitude) < 0.00015 && abs($0.longitude - coordinate.longitude) < 0.00015
        }), !Self.isGenericFavoriteName(recent.name) {
            return recent.name
        }
        return Self.coordinateLabel(coordinate)
    }

    static func coordinateLabel(_ coordinate: CLLocationCoordinate2D) -> String {
        String(format: "%.5f, %.5f", coordinate.latitude, coordinate.longitude)
    }

    private static func isGenericFavoriteName(_ name: String) -> Bool {
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.isEmpty || trimmed == "Favorite" { return true }
        // Coordinate-looking labels from older teleports.
        let parts = trimmed.split(separator: ",")
        if parts.count == 2,
           Double(parts[0].trimmingCharacters(in: .whitespaces)) != nil,
           Double(parts[1].trimmingCharacters(in: .whitespaces)) != nil {
            return true
        }
        return false
    }

    // MARK: - Engine

    /// Sends one fix to the device. The tunnel work runs off the main thread so the
    /// UI never freezes while connecting. Returns true on success.
    @discardableResult
    private func apply(
        _ coordinate: CLLocationCoordinate2D,
        pairing: PairingStore,
        markRecent: Bool,
        showBusy: Bool = true
    ) async -> Bool {
        if status == .idle || status.isDropped {
            status = .connecting
        }
        if showBusy { isBusy = true }
        lastPairing = pairing
        let myGeneration = generation
        let path = pairing.pairingPath
        let ip = TunnelConfig.targetIP
        let result = await Task.detached(priority: .userInitiated) {
            LocationEngine.set(
                latitude: coordinate.latitude,
                longitude: coordinate.longitude,
                pairingPath: path,
                deviceIP: ip
            )
        }.value
        if showBusy { isBusy = false }

        // Stop was pressed while this was connecting: undo it rather than resurrect the spoof.
        guard myGeneration == generation else {
            if case .success = result {
                _ = await Task.detached { LocationEngine.clear() }.value
            }
            return false
        }

        switch result {
        case .success:
            simulated = coordinate
            pin = coordinate
            status = .active
            lastError = nil
            if startedViaDataOff {
                startedViaDataOff = false
                dataCanComeBack = true
                UINotificationFeedbackGenerator().notificationOccurred(.success)
                postNotification(title: "Waypoint connected", body: "You can turn Mobile Data back on now.")
            }
            beginBackground()
            locationKeeper.start()
            if resendTimer == nil { startResend(pairing: pairing) }
            if healthTimer == nil { startHealth(pairing: pairing) }
            if markRecent {
                pushRecent(coordinate)
            }
            return true
        case .failure(let error):
            startedViaDataOff = false
            lastError = error.localizedDescription
            if simulated != nil {
                status = .dropped(error.localizedDescription)
                postDropNotification(error.localizedDescription)
            } else {
                status = .idle
            }
            return false
        }
    }

    /// Re-sends the current fix every few seconds so iOS keeps it (with optional drift).
    private func startResend(pairing: PairingStore) {
        resendTimer?.invalidate()
        resendTimer = Timer.scheduledTimer(withTimeInterval: 5, repeats: true) { [weak self] _ in
            Task { @MainActor in
                guard let self, let sim = self.simulated, self.isSpoofing else { return }
                // Moving already sends fresh fixes.
                let moving = self.routeActive && !self.routePaused
                guard !moving else { return }
                var target = sim
                if self.naturalDrift && !self.isLocked {
                    let r = Double.random(in: 1...6)
                    let angle = Double.random(in: 0..<(2 * .pi))
                    target = self.offset(coordinate: sim, eastMeters: r * cos(angle), northMeters: r * sin(angle))
                }
                let path = pairing.pairingPath
                let ip = TunnelConfig.targetIP
                _ = await Task.detached(priority: .utility) {
                    LocationEngine.set(latitude: target.latitude, longitude: target.longitude, pairingPath: path, deviceIP: ip)
                }.value
            }
        }
    }

    private func stopResend() {
        resendTimer?.invalidate()
        resendTimer = nil
    }

    private func startHealth(pairing: PairingStore) {
        healthTimer?.invalidate()
        healthTimer = Timer.scheduledTimer(withTimeInterval: 12, repeats: true) { [weak self] _ in
            Task { @MainActor in
                guard let self, let sim = self.simulated, !self.isBusy else { return }
                if case .dropped = self.status {
                    self.status = .reconnecting
                    await self.apply(sim, pairing: pairing, markRecent: false, showBusy: false)
                } else if !LocationEngine.isSessionActive, self.isSpoofing {
                    self.status = .reconnecting
                    await self.apply(sim, pairing: pairing, markRecent: false, showBusy: false)
                }
            }
        }
    }

    private func stopHealth() {
        healthTimer?.invalidate()
        healthTimer = nil
    }

    private func pushRecent(_ coordinate: CLLocationCoordinate2D) {
        pushNamedRecent(
            name: Self.coordinateLabel(coordinate),
            coordinate: coordinate
        )
    }

    func pushNamedRecent(name: String, coordinate: CLLocationCoordinate2D) {
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        let place = SavedPlace(
            name: trimmed.isEmpty ? Self.coordinateLabel(coordinate) : trimmed,
            latitude: coordinate.latitude,
            longitude: coordinate.longitude
        )
        recents.removeAll {
            abs($0.latitude - place.latitude) < 0.00015 && abs($0.longitude - place.longitude) < 0.00015
        }
        recents.insert(place, at: 0)
        if recents.count > 20 { recents = Array(recents.prefix(20)) }
        SavedPlace.save(recents, key: recentsKey)
    }

    private func beginBackground() {
        guard backgroundTask == .invalid else { return }
        backgroundTask = UIApplication.shared.beginBackgroundTask { [weak self] in
            // iOS calls this on the main thread and wants the task ended before it returns.
            MainActor.assumeIsolated { self?.endBackground() }
        }
    }

    private func endBackground() {
        guard backgroundTask != .invalid else { return }
        UIApplication.shared.endBackgroundTask(backgroundTask)
        backgroundTask = .invalid
    }

    private func postNotification(title: String, body: String) {
        UNUserNotificationCenter.current().requestAuthorization(options: [.alert, .sound]) { _, _ in }
        let content = UNMutableNotificationContent()
        content.title = title
        content.body = body
        content.sound = .default
        let request = UNNotificationRequest(identifier: UUID().uuidString, content: content, trigger: nil)
        UNUserNotificationCenter.current().add(request)
    }

    private func postDropNotification(_ message: String) {
        UNUserNotificationCenter.current().requestAuthorization(options: [.alert, .sound]) { _, _ in }
        let content = UNMutableNotificationContent()
        content.title = "Waypoint: spoof dropped"
        content.body = message
        content.sound = .default
        let request = UNNotificationRequest(identifier: UUID().uuidString, content: content, trigger: nil)
        UNUserNotificationCenter.current().add(request)
    }

    func offset(coordinate: CLLocationCoordinate2D, eastMeters: Double, northMeters: Double) -> CLLocationCoordinate2D {
        let earth = 6378137.0
        let dLat = northMeters / earth * (180 / .pi)
        let dLon = eastMeters / (earth * cos(coordinate.latitude * .pi / 180)) * (180 / .pi)
        return CLLocationCoordinate2D(latitude: coordinate.latitude + dLat, longitude: coordinate.longitude + dLon)
    }
}
