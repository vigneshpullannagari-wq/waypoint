import MapKit
import NetworkExtension
import SwiftUI

/// The whole app in one screen: a map, one search bar on top, one card at the bottom.
/// The card only ever shows what matters right now (home, a pin, or what's live).
struct MapHomeView: View {
    @EnvironmentObject private var session: SpoofSession
    @EnvironmentObject private var pairing: PairingStore

    @StateObject private var search = PlaceSearchCompleter()
    @StateObject private var tunnel = TunnelWatcher()
    @State private var position: MapCameraPosition = .userLocation(fallback: .automatic)
    @State private var searchText = ""
    @FocusState private var searchFocused: Bool

    // Routes
    @State private var routeStart: CLLocationCoordinate2D?
    @State private var routeEnd: CLLocationCoordinate2D?
    @State private var routeStartName: String?
    @State private var routeEndName: String?
    @State private var routeCoords: [CLLocationCoordinate2D] = []
    @State private var routeLoop = false
    @State private var isRouting = false
    @State private var routingMode: TravelMode?
    @State private var drawnPath: [CLLocationCoordinate2D] = []
    @State private var drawMode = false

    // Pin
    @State private var pinSelected = false
    @State private var isDraggingPin = false
    @State private var suppressNextMapTap = false
    @State private var pinPlaceName: String?
    @State private var pinAddress: String?

    // Sheets & prompts
    @State private var showSettings = false
    @State private var showPlaces = false
    @State private var showRouteSheet = false
    @State private var showGPXImporter = false
    @State private var showTraffic = false
    @State private var saveTarget: CLLocationCoordinate2D?
    @State private var saveName = ""
    @State private var toast: String?
    @State private var toastIcon = "checkmark"
    /// Teleport / Walk there / Drive there waiting for a yes on the card.
    @State private var pendingAction: PendingAction?
    /// Bottom card folded into a slim bar so the map gets the screen.
    @State private var cardExpanded = false
    @AppStorage("waypoint.confirmTeleport") private var confirmTeleport = true

    private struct PendingAction: Equatable {
        var coordinate: CLLocationCoordinate2D
        var name: String?
        /// nil = teleport; otherwise walk / drive there along roads.
        var mode: TravelMode?
        /// Worked out while the card is showing, so the time is real and Start uses this exact route.
        var route: [CLLocationCoordinate2D]?
        var routeKind: RouteBuilder.RouteKind?
        var seconds: TimeInterval?
        /// Trip time for this exact route at every traffic level, for the picker on the card.
        var secondsByTraffic: [TrafficLevel: TimeInterval] = [:]

        /// Same trip (ignores the route details being filled in).
        func isSameTrip(as other: PendingAction?) -> Bool {
            guard let other else { return false }
            return coordinate.latitude == other.coordinate.latitude
                && coordinate.longitude == other.coordinate.longitude
                && mode == other.mode
        }

        static func == (a: Self, b: Self) -> Bool {
            a.isSameTrip(as: b) && a.name == b.name
                && a.route?.count == b.route?.count && a.seconds == b.seconds
                && a.secondsByTraffic == b.secondsByTraffic
        }
    }

    private let cardShape = RoundedRectangle(cornerRadius: 30, style: .continuous)

    private var mapStyle: MapStyle {
        switch session.mapStyleIndex {
        case 1: return .hybrid(elevation: .realistic)
        case 2: return .imagery(elevation: .realistic)
        default: return .standard(elevation: .realistic)
        }
    }

    private var pinKey: String {
        guard let pin = session.pin else { return "" }
        return String(format: "%.6f,%.6f", pin.latitude, pin.longitude)
    }

    private var showsLiveCard: Bool {
        session.isSpoofing
            || session.status == .connecting
            || (session.status.isDropped && session.simulated != nil)
    }

    /// The pin is just the spoof marker (don't draw two markers on one spot).
    private var pinMatchesSimulated: Bool {
        guard let pin = session.pin, let sim = session.simulated else { return false }
        return SpoofSession.distance(pin, sim) < 3
    }

    private var hasNewPin: Bool {
        session.pin != nil && !pinMatchesSimulated
    }

    // MARK: - Body

    var body: some View {
        MapReader { proxy in
            Map(position: $position) {
                UserAnnotation()

                if routeCoords.count > 1 {
                    MapPolyline(coordinates: routeCoords)
                        .stroke(LocusTheme.accent.opacity(0.9), lineWidth: 5)
                }
                if drawnPath.count > 1 {
                    MapPolyline(coordinates: drawnPath)
                        .stroke(LocusTheme.accentSecondary, style: StrokeStyle(lineWidth: 4, dash: [6, 4]))
                }
                if drawMode {
                    ForEach(Array(drawnPath.enumerated()), id: \.offset) { _, point in
                        Annotation("", coordinate: point) {
                            Circle()
                                .fill(LocusTheme.accentSecondary)
                                .frame(width: 8, height: 8)
                                .overlay(Circle().stroke(.white, lineWidth: 1.5))
                        }
                    }
                }

                if let sim = session.simulated {
                    Annotation("", coordinate: sim) {
                        SpoofDot(active: session.isSpoofing, locked: session.isLocked)
                    }
                }

                if let pin = session.pin, !pinMatchesSimulated {
                    Annotation("", coordinate: pin, anchor: .bottom) {
                        MapDropPin(
                            selected: pinSelected,
                            isDragging: isDraggingPin,
                            onSelect: {
                                searchFocused = false
                                suppressMapTapBriefly()
                                withAnimation(.spring(response: 0.28, dampingFraction: 0.78)) {
                                    pinSelected.toggle()
                                }
                            },
                            onRemove: {
                                suppressMapTapBriefly()
                                withAnimation { clearPin() }
                            },
                            onDragBegan: {
                                searchFocused = false
                                suppressNextMapTap = true
                                pinSelected = false
                                isDraggingPin = true
                                pinPlaceName = nil
                            },
                            onDragMoved: { globalPoint in
                                if let coord = proxy.convert(globalPoint, from: .global) {
                                    session.pin = coord
                                }
                            },
                            onDragEnded: {
                                isDraggingPin = false
                                DispatchQueue.main.asyncAfter(deadline: .now() + 0.15) {
                                    suppressNextMapTap = false
                                }
                            }
                        )
                    }
                }
            }
            .mapStyle(mapStyle)
            .mapControlVisibility(.hidden)
            .onTapGesture { point in
                searchFocused = false
                guard !suppressNextMapTap, !isDraggingPin else { return }
                if session.isLocked && !drawMode {
                    showToast("Locked. Tap the lock to unlock.", icon: "lock.fill")
                    return
                }
                pinSelected = false
                placePin(at: point, proxy: proxy)
            }
        }
        .background(Color.black.ignoresSafeArea())
        // Overlays size to their content, so the empty map stays tappable.
        .overlay(alignment: .top) { topChrome }
        .overlay(alignment: .bottom) { bottomCard }
        .overlay(alignment: .center) { toastView }
        .animation(.spring(response: 0.3, dampingFraction: 0.85), value: toast)
        .onAppear { session.startLocationUpdates() }
        .onChange(of: session.pin?.latitude) { _, newValue in
            if newValue == nil { pinSelected = false }
        }
        .onChange(of: session.routeActive) { _, active in
            // Trip cancelled, stopped or finished: take the blue line off the map too.
            if !active {
                withAnimation(.easeOut(duration: 0.25)) { routeCoords.removeAll() }
            }
        }
        .task(id: pinKey) { await reverseGeocodePin() }
        .onReceive(NotificationCenter.default.publisher(for: .locusImportGPX)) { note in
            guard let url = note.object as? URL else { return }
            importGPX(url)
        }
        .fileImporter(isPresented: $showGPXImporter, allowedContentTypes: [.xml, .data], allowsMultipleSelection: false) { result in
            if case .success(let urls) = result, let url = urls.first {
                importGPX(url)
            }
        }
        .sheet(isPresented: $showSettings) {
            SettingsView()
        }
        .sheet(isPresented: $showTraffic) {
            TrafficSheet()
                .presentationDetents([.height(470)])
                .presentationDragIndicator(.visible)
        }
        .sheet(isPresented: $showPlaces) {
            PlacesView(
                onShowOnMap: { place in
                    showPlaces = false
                    choose(place.coordinate, name: place.name)
                },
                onPick: { place in
                    showPlaces = false
                    // Let the sheet finish closing before the alert appears.
                    DispatchQueue.main.asyncAfter(deadline: .now() + 0.45) { pick(place) }
                }
            )
            .presentationDetents([.medium, .large])
            .presentationDragIndicator(.visible)
        }
        .sheet(isPresented: $showRouteSheet) {
            RoutePlannerSheet(
                start: $routeStart,
                end: $routeEnd,
                startName: $routeStartName,
                endName: $routeEndName,
                isRouting: $isRouting,
                loop: $routeLoop,
                routeCoords: routeCoords,
                onBuild: buildRoadRoute,
                onPlay: playRoute,
                onImportGPX: {
                    showRouteSheet = false
                    DispatchQueue.main.asyncAfter(deadline: .now() + 0.4) { showGPXImporter = true }
                },
                onExportGPX: exportGPX,
                onDraw: {
                    showRouteSheet = false
                    drawnPath.removeAll()
                    drawMode = true
                },
                onClear: {
                    routeCoords.removeAll()
                }
            )
            .presentationDetents([.medium, .large])
            .presentationDragIndicator(.visible)
        }
        .alert("Name this place", isPresented: Binding(
            get: { saveTarget != nil },
            set: { if !$0 { saveTarget = nil } }
        )) {
            TextField("e.g. Home, College, Gym", text: $saveName)
                .textInputAutocapitalization(.words)
            Button("Cancel", role: .cancel) { saveTarget = nil }
            Button("Save") { confirmSave() }
        } message: {
            Text("It’ll show up on the home card and in Places.")
        }
    }

    // MARK: - Top: search bar

    private var statusColor: Color {
        switch session.status {
        case .active: return session.isLocked ? LocusTheme.accent : LocusTheme.statusGood
        case .connecting, .reconnecting: return LocusTheme.statusWarn
        case .dropped: return LocusTheme.statusBad
        case .idle: return tunnel.connected ? Color.secondary.opacity(0.6) : LocusTheme.statusWarn
        }
    }

    private var topChrome: some View {
        VStack(spacing: 10) {
            searchBar

            if searchFocused || !searchText.isEmpty {
                searchResults
            } else {
                if !tunnel.connected && session.status == .idle {
                    Button(action: LocalDevVPN.openOrInstall) {
                        HStack(spacing: 8) {
                            Image(systemName: "exclamationmark.shield.fill")
                                .foregroundStyle(LocusTheme.statusWarn)
                            Text("LocalDevVPN is off")
                                .font(.subheadline.weight(.semibold))
                            Spacer(minLength: 4)
                            Text("Turn on")
                                .font(.subheadline.weight(.semibold))
                                .foregroundStyle(LocusTheme.accent)
                        }
                        .padding(.horizontal, 14)
                        .padding(.vertical, 10)
                        .locusGlass(.regular, in: Capsule())
                        .contentShape(Capsule())
                    }
                    .buttonStyle(.plain)
                    .transition(.move(edge: .top).combined(with: .opacity))
                }
                mapButtons
                    .frame(maxWidth: .infinity, alignment: .trailing)
            }
        }
        .padding(.horizontal, 16)
        .safeAreaPadding(.top, 6)
        .animation(.easeInOut(duration: 0.2), value: tunnel.connected)
    }

    private var searchBar: some View {
        HStack(spacing: 10) {
            Circle()
                .fill(statusColor)
                .frame(width: 9, height: 9)
                .shadow(color: statusColor.opacity(0.7), radius: 4)
                .accessibilityHidden(true)

            TextField("Search or paste coordinates", text: $searchText)
                .textInputAutocapitalization(.words)
                .autocorrectionDisabled()
                .focused($searchFocused)
                .submitLabel(.search)
                .onSubmit(submitSearch)
                .onChange(of: searchText) { _, value in
                    search.query = Format.parseCoordinate(value) == nil ? value : ""
                }

            if searchFocused || !searchText.isEmpty {
                Button {
                    searchText = ""
                    search.query = ""
                    searchFocused = false
                } label: {
                    Image(systemName: "xmark.circle.fill")
                        .font(.title3)
                        .foregroundStyle(.secondary)
                }
                .buttonStyle(.plain)
                .accessibilityLabel("Close search")
            } else {
                Image(systemName: "magnifyingglass")
                    .font(.body.weight(.semibold))
                    .foregroundStyle(.secondary)
                    .frame(width: 30, height: 30)
                    .accessibilityHidden(true)
            }
        }
        .padding(.leading, 16)
        .padding(.trailing, 10)
        .frame(height: 52)
        .locusGlass(.regular, in: Capsule())
        .contentShape(Capsule())
    }

    @ViewBuilder
    private var searchResults: some View {
        let coordinate = Format.parseCoordinate(searchText)
        let saved = searchText.isEmpty ? Array(session.favorites.prefix(3)) : session.favorites.filter {
            $0.name.localizedCaseInsensitiveContains(searchText)
        }.prefix(3).map { $0 }
        let recents = searchText.isEmpty ? Array(session.recents.prefix(3)) : []
        let completions = Array(search.results.prefix(5))

        if coordinate != nil || !saved.isEmpty || !recents.isEmpty || !completions.isEmpty {
            VStack(alignment: .leading, spacing: 0) {
                if let coordinate {
                    ResultRow(icon: "scope", tint: LocusTheme.accent, title: "Go to coordinates", subtitle: Format.coordinate(coordinate)) {
                        choose(coordinate, name: nil)
                    }
                }
                ForEach(saved) { place in
                    ResultRow(icon: PlaceStyle.icon(for: place.name), tint: PlaceStyle.tint(for: place.name), title: place.name, subtitle: "Saved") {
                        choose(place.coordinate, name: place.name)
                    }
                }
                ForEach(recents) { place in
                    ResultRow(icon: "clock", tint: .secondary, title: place.name, subtitle: "Recent") {
                        choose(place.coordinate, name: place.name)
                    }
                }
                ForEach(completions, id: \.self) { item in
                    ResultRow(icon: "mappin", tint: LocusTheme.accentSecondary, title: item.title, subtitle: item.subtitle.isEmpty ? nil : item.subtitle) {
                        select(completion: item)
                    }
                }
            }
            .padding(.vertical, 6)
            .locusGlass(.regular, in: RoundedRectangle(cornerRadius: 22, style: .continuous))
            .contentShape(RoundedRectangle(cornerRadius: 22, style: .continuous))
        }
    }

    private var mapButtons: some View {
        VStack(spacing: 0) {
            Menu {
                Picker("Map style", selection: $session.mapStyleIndex) {
                    Label("Standard", systemImage: "map").tag(0)
                    Label("Hybrid", systemImage: "globe.asia.australia").tag(1)
                    Label("Satellite", systemImage: "globe").tag(2)
                }
            } label: {
                Image(systemName: "map")
                    .font(.body.weight(.semibold))
                    .frame(width: 44, height: 44)
                    .contentShape(Rectangle())
            }
            .accessibilityLabel("Map style")

            Divider().frame(width: 24).opacity(0.5)

            Button {
                searchFocused = false
                goToCurrentLocation()
            } label: {
                Image(systemName: "location.fill")
                    .font(.body.weight(.semibold))
                    .frame(width: 44, height: 44)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel(session.isSpoofing ? "Show spoofed location" : "Show my location")
        }
        .foregroundStyle(.primary)
        .locusGlass(.regular, in: Capsule())
        .contentShape(Capsule())
    }

    // MARK: - Bottom card

    /// Drawing and the mobile-data steps always need the full card.
    private var cardMustBeOpen: Bool {
        cardState == .drawing || cardState == .waitingForData || cardState == .confirm
    }

    private var bottomCard: some View {
        Group {
            if cardExpanded || cardMustBeOpen {
                expandedCard
                    .transition(.move(edge: .bottom).combined(with: .opacity))
            } else {
                collapsedBar
                    .transition(.move(edge: .bottom).combined(with: .opacity))
            }
        }
        .padding(.horizontal, 10)
        .padding(.bottom, 4)
        // Swipe down to fold, up to open.
        .gesture(
            DragGesture(minimumDistance: 14)
                .onEnded { value in
                    if value.translation.height > 30 { setCard(expanded: false) }
                    else if value.translation.height < -30 { setCard(expanded: true) }
                }
        )
        .animation(.spring(response: 0.36, dampingFraction: 0.88), value: cardExpanded)
        .animation(.spring(response: 0.34, dampingFraction: 0.88), value: cardState)
        .onChange(of: cardState) { _, state in
            switch state {
            case .pin, .drawing, .waitingForData, .confirm: setCard(expanded: true)
            case .home: setCard(expanded: false)
            case .live:
                // Just teleported / started: fold so you can see the map.
                if !session.dataCanComeBack { setCard(expanded: false) }
            }
        }
        .onChange(of: pinKey) { _, key in
            // A new pin while spoofing: open so Jump / Walk / Drive are right there.
            if !key.isEmpty && hasNewPin && !session.routeActive { setCard(expanded: true) }
        }
        .onChange(of: session.dataCanComeBack) { _, show in
            if show { setCard(expanded: true) }
        }
    }

    private func setCard(expanded: Bool) {
        guard cardExpanded != expanded else { return }
        cardExpanded = expanded
        UISelectionFeedbackGenerator().selectionChanged()
    }

    private var expandedCard: some View {
        VStack(spacing: 0) {
            if !cardMustBeOpen {
                Button { setCard(expanded: false) } label: {
                    Capsule()
                        .fill(Color.secondary.opacity(0.45))
                        .frame(width: 40, height: 5)
                        .frame(maxWidth: .infinity)
                        .padding(.top, 8)
                        .padding(.bottom, 2)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel("Make smaller")
            }
            cardContent
                .padding(.horizontal, 18)
                .padding(.top, cardMustBeOpen ? 18 : 8)
                .padding(.bottom, 14)
                .frame(maxWidth: .infinity, alignment: .leading)
            if !cardMustBeOpen {
                Divider().opacity(0.5)
                tabBar
                    .padding(.horizontal, 8)
                    .padding(.top, 4)
                    .padding(.bottom, 6)
            }
        }
        .locusGlass(.regular, in: cardShape)
        .contentShape(cardShape)
    }

    // MARK: Folded bar

    private var collapsedTitle: String {
        switch cardState {
        case .live: return liveTitle
        case .pin: return pinPlaceName ?? "Dropped pin"
        default: return "Where to?"
        }
    }

    private var collapsedSubtitle: String {
        switch cardState {
        case .live:
            if session.routeActive {
                return "\(Int(session.liveSpeedKmh.rounded())) km/h · \(session.motionLabel ?? "Starting") · \(Format.distance(session.routeRemainingMeters)) left"
            }
            return session.simulatedLabel ?? session.simulated.map(Format.coordinate) ?? "Starting…"
        case .pin:
            return pinAddress ?? session.pin.map(Format.coordinate) ?? ""
        default:
            if !tunnel.connected { return "Turn on LocalDevVPN" }
            return session.favorites.isEmpty ? "Tap to search, save and plan" : "\(session.favorites.count) saved place\(session.favorites.count == 1 ? "" : "s")"
        }
    }

    private var collapsedIcon: String {
        switch cardState {
        case .live:
            if session.isLocked { return "lock.fill" }
            return session.routeActive ? session.travelMode.icon : "location.fill"
        case .pin: return "mappin"
        default: return "magnifyingglass"
        }
    }

    private var collapsedTint: Color {
        switch cardState {
        case .live: return liveColor
        case .pin: return LocusTheme.danger
        default: return statusColor
        }
    }

    private var collapsedBar: some View {
        VStack(spacing: 0) {
            HStack(spacing: 12) {
                Button { setCard(expanded: true) } label: {
                    HStack(spacing: 12) {
                        ZStack {
                            Circle().fill(collapsedTint.opacity(0.18)).frame(width: 38, height: 38)
                            Image(systemName: collapsedIcon)
                                .font(.subheadline.weight(.bold))
                                .foregroundStyle(collapsedTint)
                        }
                        VStack(alignment: .leading, spacing: 1) {
                            Text(collapsedTitle)
                                .font(.subheadline.weight(.bold))
                                .foregroundStyle(.primary)
                                .lineLimit(1)
                            Text(collapsedSubtitle)
                                .font(.caption)
                                .foregroundStyle(.secondary)
                                .lineLimit(1)
                        }
                        Spacer(minLength: 0)
                        Image(systemName: "chevron.up")
                            .font(.caption.weight(.bold))
                            .foregroundStyle(.tertiary)
                    }
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityHint("Shows the full card")

                // One quick action so you rarely need to open the card.
                switch cardState {
                case .live:
                    if session.routeActive {
                        CircleButton(
                            systemName: session.isLocked ? "lock.fill" : "lock.open",
                            tint: session.isLocked ? LocusTheme.accent : nil,
                            label: session.isLocked ? "Unlock" : "Lock"
                        ) {
                            toggleLock()
                        }
                        CircleButton(systemName: session.routePaused ? "play.fill" : "pause.fill", label: session.routePaused ? "Resume" : "Pause") {
                            session.toggleRoutePause()
                        }
                    }
                    CircleButton(systemName: "stop.fill", tint: LocusTheme.danger, label: "Stop and return to real location") {
                        UIImpactFeedbackGenerator(style: .rigid).impactOccurred()
                        session.stop(pairing: pairing)
                    }
                case .pin:
                    if let pin = session.pin {
                        Button {
                            requestTeleport(pin, name: pinPlaceName)
                        } label: {
                            Text("Teleport")
                                .font(.subheadline.weight(.bold))
                                .foregroundStyle(.black)
                                .padding(.horizontal, 16)
                                .frame(height: 38)
                                .background(Capsule().fill(LocusTheme.accent))
                        }
                        .buttonStyle(.plain)
                        .disabled(session.isBusy)
                    }
                default:
                    EmptyView()
                }
            }
            .padding(.horizontal, 12)
            .frame(height: 62)

            if session.routeActive && cardState == .live {
                ProgressView(value: session.routeProgress)
                    .tint(LocusTheme.accent)
                    .padding(.horizontal, 16)
                    .padding(.bottom, 8)
            }
        }
        .locusGlass(.regular, in: RoundedRectangle(cornerRadius: 26, style: .continuous))
        .contentShape(RoundedRectangle(cornerRadius: 26, style: .continuous))
    }

    private enum CardState: Equatable { case drawing, waitingForData, confirm, live, pin, home }

    private var cardState: CardState {
        if drawMode { return .drawing }
        if session.waitingForDataOff { return .waitingForData }
        if pendingAction != nil { return .confirm }
        if showsLiveCard { return .live }
        if session.pin != nil { return .pin }
        return .home
    }

    @ViewBuilder
    private var cardContent: some View {
        switch cardState {
        case .drawing: drawingCard
        case .waitingForData: mobileDataCard
        case .confirm: if let action = pendingAction { confirmCard(action) }
        case .live: liveCard
        case .pin: if let pin = session.pin { pinCard(pin) }
        case .home: homeCard
        }
    }

    // Home: "Where to?" + saved places

    private var homeCard: some View {
        VStack(alignment: .leading, spacing: 14) {
            VStack(alignment: .leading, spacing: 4) {
                Text("Where to?")
                    .font(.title2.weight(.bold))
                HStack(spacing: 6) {
                    Circle().fill(statusColor).frame(width: 7, height: 7)
                    Text(tunnel.connected ? "Using your real location · ready" : "Using your real location · turn on LocalDevVPN")
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                }
            }

            VStack(alignment: .leading, spacing: 8) {
                SectionLabel(title: "Saved", actionTitle: session.favorites.isEmpty ? nil : "See all") { showPlaces = true }
                savedChips(emptyHint: "Drop a pin and tap ☆ to save places here.")
            }

            if !session.recents.isEmpty {
                VStack(alignment: .leading, spacing: 8) {
                    SectionLabel(title: "Recent", actionTitle: "See all") { showPlaces = true }
                    recentChips
                }
            }
        }
    }

    /// Horizontal row of saved places. Tapping one teleports there.
    @ViewBuilder
    private func savedChips(emptyHint: String?) -> some View {
        if session.favorites.isEmpty {
            if let emptyHint {
                HStack(spacing: 8) {
                    Image(systemName: "star")
                        .foregroundStyle(.secondary)
                    Text(emptyHint)
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                }
            }
        } else {
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 8) {
                    ForEach(session.favorites) { place in
                        PlaceChip(place: place) {
                            UIImpactFeedbackGenerator(style: .light).impactOccurred()
                            pick(place)
                        }
                        .contextMenu {
                            Button {
                                choose(place.coordinate, name: place.name)
                            } label: {
                                Label("Show on map", systemImage: "map")
                            }
                            Button(role: .destructive) {
                                session.removeFavorite(place)
                            } label: {
                                Label("Remove", systemImage: "trash")
                            }
                        }
                    }
                }
                .padding(.vertical, 2)
            }
            .scrollClipDisabled()
        }
    }

    private var recentChips: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 8) {
                ForEach(session.recents.prefix(6)) { place in
                    Button {
                        UIImpactFeedbackGenerator(style: .light).impactOccurred()
                        pick(place)
                    } label: {
                        HStack(spacing: 6) {
                            Image(systemName: "clock")
                                .font(.caption.weight(.semibold))
                                .foregroundStyle(.secondary)
                            Text(place.name)
                                .font(.subheadline.weight(.medium))
                                .foregroundStyle(.primary)
                                .lineLimit(1)
                        }
                        .padding(.horizontal, 12)
                        .frame(height: 36)
                        .background(Capsule().stroke(Color.primary.opacity(0.12), lineWidth: 1))
                        .contentShape(Capsule())
                    }
                    .buttonStyle(.plain)
                }
            }
            .padding(.vertical, 1)
        }
        .scrollClipDisabled()
    }

    /// A place was picked from a list: just show it on the map (no question yet).
    private func pick(_ place: SavedPlace) {
        choose(place.coordinate, name: place.name)
    }

    /// Teleport, asking first (on the card) unless turned off in Settings.
    private func requestTeleport(_ coordinate: CLLocationCoordinate2D, name: String?) {
        UISelectionFeedbackGenerator().selectionChanged()
        if confirmTeleport {
            pendingAction = PendingAction(coordinate: coordinate, name: name, mode: nil)
        } else {
            perform(PendingAction(coordinate: coordinate, name: name, mode: nil))
        }
    }

    /// Walk / Drive there, asking first (on the card) unless turned off in Settings.
    private func requestTravel(_ coordinate: CLLocationCoordinate2D, mode: TravelMode) {
        UISelectionFeedbackGenerator().selectionChanged()
        if confirmTeleport {
            let action = PendingAction(coordinate: coordinate, name: pinPlaceName, mode: mode)
            pendingAction = action
            prepareTrip(action)
        } else {
            perform(PendingAction(coordinate: coordinate, name: pinPlaceName, mode: mode))
        }
    }

    /// While the card asks "Drive to …?", find the real route, preview it on the map,
    /// and work out the trip time with the same traffic model the trip will use.
    private func prepareTrip(_ action: PendingAction) {
        guard let mode = action.mode, let start = session.simulated ?? session.realCoordinate else { return }
        Task {
            let route = await RouteBuilder.smartRoute(from: start, to: action.coordinate, mode: mode)
            let path = RoutePath(route.points)
            // Time the same route at every traffic level, all at once.
            let times = await withTaskGroup(of: (TrafficLevel, TimeInterval).self) { group in
                for level in TrafficLevel.allCases {
                    group.addTask(priority: .userInitiated) {
                        (level, MotionModel.estimateDuration(of: path, mode: mode, base: mode.baseSpeed, traffic: level))
                    }
                }
                var result: [TrafficLevel: TimeInterval] = [:]
                for await (level, seconds) in group { result[level] = seconds }
                return result
            }
            // Still the same question on screen?
            guard var current = pendingAction, current.isSameTrip(as: action) else { return }
            current.route = route.points
            current.routeKind = route.kind
            current.secondsByTraffic = times
            current.seconds = times[session.trafficLevel]
            pendingAction = current
            withAnimation(.easeInOut(duration: 0.25)) { routeCoords = route.points }
        }
    }

    /// Four small tiles: traffic level + trip time on this route. Tap to choose.
    private func trafficPicker(_ times: [TrafficLevel: TimeInterval]) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("TRAFFIC")
                .font(.caption.weight(.bold))
                .foregroundStyle(.secondary)
                .tracking(0.5)
            HStack(spacing: 8) {
                ForEach(TrafficLevel.allCases) { level in
                    let selected = session.trafficLevel == level
                    Button {
                        UISelectionFeedbackGenerator().selectionChanged()
                        withAnimation(.easeInOut(duration: 0.15)) { session.trafficLevel = level }
                    } label: {
                        VStack(spacing: 4) {
                            Image(systemName: level.icon)
                                .font(.subheadline.weight(.semibold))
                                .frame(height: 18)
                            Text(level == .empty ? "Empty" : level.title)
                                .font(.caption2.weight(.semibold))
                                .lineLimit(1)
                            Text(times[level].map(Format.duration) ?? "—")
                                .font(.caption.weight(.bold).monospacedDigit())
                                .lineLimit(1)
                                .minimumScaleFactor(0.75)
                        }
                        .foregroundStyle(selected ? Color.black : Color.primary)
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 8)
                        .background(
                            RoundedRectangle(cornerRadius: 14, style: .continuous)
                                .fill(selected ? LocusTheme.accent : Color.primary.opacity(0.06))
                        )
                        .contentShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel("\(level.title) traffic, \(times[level].map(Format.duration) ?? "unknown")")
                    .accessibilityAddTraits(selected ? .isSelected : [])
                }
            }
        }
    }

    private func cancelPending() {
        if pendingAction?.route != nil && !session.routeActive {
            withAnimation(.easeOut(duration: 0.2)) { routeCoords.removeAll() }
        }
        pendingAction = nil
    }

    private func perform(_ action: PendingAction) {
        pendingAction = nil
        if let mode = action.mode {
            if let route = action.route, route.count > 1 {
                startTrip(route, kind: action.routeKind ?? .roads, mode: mode, name: action.name)
            } else {
                travelToPin(action.coordinate, mode: mode)
            }
        } else {
            UIImpactFeedbackGenerator(style: .medium).impactOccurred()
            session.teleport(to: action.coordinate, name: action.name, pairing: pairing)
        }
    }

    // Confirm: shown in the card instead of a pop-up

    private func confirmCard(_ action: PendingAction) -> some View {
        let from = session.simulated ?? session.realCoordinate
        let away = from.map { SpoofSession.distance($0, action.coordinate) }
        let place = action.name ?? "this spot"
        let title: String
        let detail: String
        let button: String
        let icon: String
        switch action.mode {
        case .some(.drive):
            title = "Drive to \(place)?"
            detail = "Along real roads with traffic. You can pause or stop anytime."
            button = "Start driving"
            icon = "car.fill"
        case .some(.walk):
            title = "Walk to \(place)?"
            detail = "Along real roads and paths. You can pause or stop anytime."
            button = "Start walking"
            icon = "figure.walk"
        case .none:
            title = "Teleport to \(place)?"
            detail = "Your location jumps there instantly."
            button = "Teleport"
            icon = "location.north.fill"
        }

        return VStack(alignment: .leading, spacing: 18) {
            HStack(alignment: .center, spacing: 14) {
                PlaceIcon(name: action.name ?? "", size: 54)
                VStack(alignment: .leading, spacing: 4) {
                    Text(title)
                        .font(.title3.weight(.bold))
                        .lineLimit(2)
                        .fixedSize(horizontal: false, vertical: true)
                    Text(detail)
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }

            HStack(spacing: 8) {
                if let mode = action.mode {
                    if let route = action.route, let seconds = action.secondsByTraffic[session.trafficLevel] ?? action.seconds {
                        InfoPill(icon: "clock", text: Format.duration(seconds))
                        InfoPill(icon: "point.topleft.down.to.point.bottomright.curvepath", text: "\(Format.distance(SpoofSession.length(of: route))) by road")
                    } else {
                        HStack(spacing: 6) {
                            ProgressView().controlSize(.mini)
                            Text("Finding route…")
                                .font(.caption.weight(.semibold))
                                .foregroundStyle(.secondary)
                        }
                        .padding(.horizontal, 10)
                        .frame(height: 28)
                        .background(Capsule().fill(Color.primary.opacity(0.07)))
                        if let away {
                            InfoPill(icon: mode.icon, text: "\(Format.distance(away)) away")
                        }
                    }
                } else {
                    if let away {
                        InfoPill(icon: "point.topleft.down.to.point.bottomright.curvepath", text: "\(Format.distance(away)) away")
                    }
                    InfoPill(icon: "bolt.fill", text: "Instant")
                }
            }
            if action.mode != nil && !action.secondsByTraffic.isEmpty {
                trafficPicker(action.secondsByTraffic)
            }

            if action.routeKind == .joinedNearestRoad {
                Label("No road goes right to this spot, so the last short bit is on foot-paths.", systemImage: "road.lanes")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            } else if action.routeKind == .straightLine {
                Label("No roads nearby. This trip goes in a straight line.", systemImage: "arrow.up.right")
                    .font(.caption)
                    .foregroundStyle(LocusTheme.statusWarn)
            }

            VStack(spacing: 10) {
                PrimaryButton(title: button, systemImage: icon) {
                    perform(action)
                }
                .disabled(session.isBusy)
                Button {
                    cancelPending()
                } label: {
                    Text("Cancel")
                        .font(.body.weight(.semibold))
                        .foregroundStyle(.primary)
                        .frame(maxWidth: .infinity)
                        .frame(height: 46)
                        .background(Capsule().fill(Color.primary.opacity(0.07)))
                        .contentShape(Capsule())
                }
                .buttonStyle(.plain)
            }
        }
    }

    // Pin: name, Teleport, Walk / Drive there

    private func pinCard(_ pin: CLLocationCoordinate2D) -> some View {
        let title = pinPlaceName ?? "Dropped pin"
        return VStack(alignment: .leading, spacing: 16) {
            HStack(alignment: .top, spacing: 12) {
                PlaceIcon(name: pinPlaceName ?? "", size: 44)
                VStack(alignment: .leading, spacing: 3) {
                    Text(title)
                        .font(.title3.weight(.bold))
                        .lineLimit(1)
                    Text(pinAddress ?? Format.coordinate(pin))
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                        .lineLimit(2)
                }
                Spacer(minLength: 0)
                CircleButton(
                    systemName: session.isFavorite(pin) ? "star.fill" : "star",
                    tint: session.isFavorite(pin) ? LocusTheme.statusWarn : nil,
                    label: session.isFavorite(pin) ? "Remove from Places" : "Save place"
                ) {
                    askToSave(pin, suggested: pinPlaceName ?? pinAddress)
                }
                CircleButton(systemName: "xmark", label: "Close") {
                    withAnimation { clearPin() }
                }
            }

            PrimaryButton(title: session.isBusy ? "Connecting…" : "Teleport here", systemImage: "location.north.fill") {
                requestTeleport(pin, name: pinPlaceName)
            }
            .disabled(session.isBusy)

            travelButtons(to: pin)
                .disabled(session.isBusy)
        }
        .contextMenu {
            Button {
                UIPasteboard.general.string = Format.coordinate(pin)
                showToast("Coordinates copied", icon: "doc.on.doc")
            } label: {
                Label("Copy coordinates", systemImage: "doc.on.doc")
            }
        }
    }

    private func travelButtons(to pin: CLLocationCoordinate2D) -> some View {
        HStack(spacing: 10) {
            ForEach(TravelMode.allCases) { mode in
                TravelButton(
                    mode: mode,
                    speedKmh: session.averageSpeed(for: mode) * 3.6,
                    isLoading: routingMode == mode
                ) {
                    requestTravel(pin, mode: mode)
                }
                .disabled(routingMode != nil)
            }
        }
    }

    // Live: what's happening + Stop

    private var liveTitle: String {
        if session.status == .connecting { return "Connecting…" }
        if case .reconnecting = session.status { return "Reconnecting…" }
        if session.status.isDropped { return "Connection lost" }
        if session.isLocked && !session.routeActive { return "Locked" }
        if session.routeActive {
            if session.routePaused { return "Paused" }
            let verb = session.travelMode == .drive ? "Driving" : "Walking"
            return session.isLocked ? "\(verb) · locked" : verb
        }
        return "You’re here"
    }

    /// Green when moving freely, amber in slow traffic / turns, red when stuck or stopped.
    private var trafficColor: Color {
        switch session.motionLabel {
        case "Moving with traffic", "Open road", "Walking": return LocusTheme.statusGood
        case "Stuck in traffic", "Waiting at a signal", "Waiting to cross": return LocusTheme.statusBad
        case nil, "Paused": return .secondary
        default: return LocusTheme.statusWarn
        }
    }

    private var liveColor: Color {
        switch session.status {
        case .active: return session.isLocked ? LocusTheme.accent : LocusTheme.statusGood
        case .dropped: return LocusTheme.statusBad
        default: return LocusTheme.statusWarn
        }
    }

    private var liveCard: some View {
        VStack(alignment: .leading, spacing: 16) {
            HStack(alignment: .center, spacing: 12) {
                ZStack {
                    Circle().fill(liveColor.opacity(0.18)).frame(width: 44, height: 44)
                    Image(systemName: session.isLocked ? "lock.fill" : (session.routeActive ? session.travelMode.icon : "location.fill"))
                        .font(.body.weight(.bold))
                        .foregroundStyle(liveColor)
                }
                VStack(alignment: .leading, spacing: 3) {
                    Text(liveTitle)
                        .font(.title3.weight(.bold))
                    Text(session.simulatedLabel ?? session.simulated.map(Format.coordinate) ?? "Starting…")
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                }
                Spacer(minLength: 0)
                if let sim = session.simulated, session.isSpoofing {
                    CircleButton(
                        systemName: session.isFavorite(sim) ? "star.fill" : "star",
                        tint: session.isFavorite(sim) ? LocusTheme.statusWarn : nil,
                        label: session.isFavorite(sim) ? "Remove from Places" : "Save this spot"
                    ) {
                        askToSave(sim, suggested: session.simulatedLabel)
                    }
                    CircleButton(
                        systemName: session.isLocked ? "lock.fill" : "lock.open",
                        tint: session.isLocked ? LocusTheme.accent : nil,
                        label: session.isLocked ? "Unlock" : "Lock here"
                    ) {
                        toggleLock()
                    }
                }
            }

            if session.dataCanComeBack {
                Button {
                    session.dataCanComeBack = false
                } label: {
                    InfoBanner(icon: "checkmark.circle.fill", tint: LocusTheme.statusGood, text: "Connected. You can turn Mobile Data back on.")
                }
                .buttonStyle(.plain)
            } else if session.status.isDropped && session.cellularOnly {
                InfoBanner(icon: "antenna.radiowaves.left.and.right.slash", tint: LocusTheme.statusWarn, text: "Turn off Mobile Data for a moment to reconnect.")
            }

            if session.routeActive {
                VStack(alignment: .leading, spacing: 8) {
                    HStack(alignment: .center, spacing: 12) {
                        VStack(spacing: 0) {
                            Text("\(Int(session.liveSpeedKmh.rounded()))")
                                .font(.title2.weight(.bold).monospacedDigit())
                                .contentTransition(.numericText())
                                .animation(.easeOut(duration: 0.4), value: Int(session.liveSpeedKmh.rounded()))
                            Text("km/h")
                                .font(.caption2.weight(.semibold))
                                .foregroundStyle(.secondary)
                        }
                        .frame(width: 54, height: 54)
                        .background(Circle().fill(Color.primary.opacity(0.07)))
                        VStack(alignment: .leading, spacing: 2) {
                            Text(session.motionLabel ?? "Starting…")
                                .font(.subheadline.weight(.semibold))
                                .foregroundStyle(trafficColor)
                            Text("\(Format.distance(session.routeRemainingMeters)) · about \(Format.duration(session.routeSecondsLeft)) left")
                                .font(.subheadline.monospacedDigit())
                                .foregroundStyle(.secondary)
                        }
                        Spacer()
                        CircleButton(systemName: session.routePaused ? "play.fill" : "pause.fill", label: session.routePaused ? "Resume" : "Pause") {
                            session.toggleRoutePause()
                        }
                    }
                    ProgressView(value: session.routeProgress)
                        .tint(LocusTheme.accent)
                }
            } else if session.isLocked {
                Text("Nothing can move you until you unlock. If the connection drops, Waypoint puts you back here when you open it.")
                    .font(.footnote)
                    .foregroundStyle(.secondary)
            } else if hasNewPin, let pin = session.pin {
                VStack(alignment: .leading, spacing: 10) {
                    Text(pinPlaceName ?? pinAddress ?? "New pin")
                        .font(.footnote.weight(.semibold))
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                    HStack(spacing: 10) {
                        CompactAction(title: "Jump", systemImage: "location.north.fill", prominent: true) {
                            requestTeleport(pin, name: pinPlaceName)
                        }
                        ForEach(TravelMode.allCases) { mode in
                            CompactAction(
                                title: mode == .walk ? "Walk" : "Drive",
                                systemImage: mode.icon,
                                isLoading: routingMode == mode
                            ) {
                                requestTravel(pin, mode: mode)
                            }
                            .disabled(routingMode != nil)
                        }
                    }
                }
                .disabled(session.isBusy)
            } else if session.isSpoofing && !session.favorites.isEmpty {
                savedChips(emptyHint: nil)
            }

            Button {
                UIImpactFeedbackGenerator(style: .rigid).impactOccurred()
                session.stop(pairing: pairing)
            } label: {
                Text(session.status == .connecting ? "Cancel" : "Stop & return to real location")
                    .font(.body.weight(.semibold))
                    .foregroundStyle(LocusTheme.danger)
                    .frame(maxWidth: .infinity)
                    .frame(height: 46)
                    .background(Capsule().fill(LocusTheme.danger.opacity(0.12)))
                    .contentShape(Capsule())
            }
            .buttonStyle(.plain)
        }
    }

    // Mobile data: guide

    private var mobileDataCard: some View {
        VStack(alignment: .leading, spacing: 16) {
            HStack(spacing: 12) {
                ZStack {
                    Circle().fill(LocusTheme.statusWarn.opacity(0.18)).frame(width: 44, height: 44)
                    Image(systemName: "antenna.radiowaves.left.and.right.slash")
                        .font(.body.weight(.bold))
                        .foregroundStyle(LocusTheme.statusWarn)
                }
                VStack(alignment: .leading, spacing: 2) {
                    Text("Turn off Mobile Data")
                        .font(.title3.weight(.bold))
                    Text("Just for a few seconds while Waypoint connects.")
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                }
            }
            VStack(alignment: .leading, spacing: 10) {
                StepLine(number: 1, text: "Keep LocalDevVPN on.")
                StepLine(number: 2, text: "Control Center → turn off Mobile Data (or Airplane Mode on).")
                StepLine(number: 3, text: "Waypoint connects by itself. Then turn data back on.")
            }
            HStack(spacing: 10) {
                ProgressView()
                Text("Waiting…")
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
                Spacer()
                Button("Cancel") { session.cancelWaitingForDataOff() }
                    .font(.subheadline.weight(.semibold))
            }
        }
    }

    // Drawing a path (from Route)

    private var drawingCard: some View {
        VStack(alignment: .leading, spacing: 16) {
            VStack(alignment: .leading, spacing: 2) {
                Text("Draw your path")
                    .font(.title3.weight(.bold))
                Text(drawnPath.isEmpty ? "Tap the map to add points." : "\(drawnPath.count) points · \(Format.distance(SpoofSession.length(of: drawnPath)))")
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
            }
            HStack(spacing: 10) {
                CircleButton(systemName: "arrow.uturn.backward", label: "Undo") {
                    _ = drawnPath.popLast()
                }
                .disabled(drawnPath.isEmpty)
                CircleButton(systemName: "xmark", label: "Cancel") {
                    drawnPath.removeAll()
                    drawMode = false
                }
                PrimaryButton(title: "Done", systemImage: "checkmark") {
                    routeCoords = RouteBuilder.sample(coordinates: drawnPath, every: 10)
                    drawnPath.removeAll()
                    drawMode = false
                    showRouteSheet = true
                }
                .disabled(drawnPath.count < 2)
            }
        }
    }

    private var tabBar: some View {
        HStack(spacing: 0) {
            BarTab(title: "Places", systemName: "star.fill") { showPlaces = true }
            BarTab(title: "Route", systemName: "point.topleft.down.to.point.bottomright.curvepath") { showRouteSheet = true }
            BarTab(
                title: "Traffic",
                systemName: session.trafficLevel.icon,
                active: session.trafficLevel != .normal
            ) { showTraffic = true }
            BarTab(title: "Settings", systemName: "gearshape.fill") { showSettings = true }
        }
    }

    @ViewBuilder
    private var toastView: some View {
        if let toast {
            Label(toast, systemImage: toastIcon)
                .font(.subheadline.weight(.semibold))
                .padding(.horizontal, 16)
                .padding(.vertical, 10)
                .locusGlass(.regular, in: Capsule())
                .transition(.scale(scale: 0.9).combined(with: .opacity))
                .allowsHitTesting(false)
        }
    }

    // MARK: - Actions

    private func toggleLock() {
        UISelectionFeedbackGenerator().selectionChanged()
        if session.isLocked {
            session.unlock()
            showToast("Unlocked", icon: "lock.open.fill")
        } else {
            session.lock()
            if session.isLocked {
                showToast(session.routeActive ? "Locked. The trip keeps going." : "Locked here", icon: "lock.fill")
            }
        }
    }

    private func suppressMapTapBriefly() {
        suppressNextMapTap = true
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.05) {
            suppressNextMapTap = false
        }
    }

    private func clearPin() {
        session.pin = nil
        pinSelected = false
        pinPlaceName = nil
        pinAddress = nil
    }

    private func placePin(at point: CGPoint, proxy: MapProxy) {
        guard let coord = proxy.convert(point, from: .local) else { return }
        if drawMode {
            drawnPath.append(coord)
            UISelectionFeedbackGenerator().selectionChanged()
        } else {
            session.pin = coord
            pinPlaceName = nil
            pinSelected = false
        }
    }

    /// Street address for the pin. Skipped while moving so Apple's geocoder isn't
    /// hammered on every route step.
    private func reverseGeocodePin() async {
        pinAddress = nil
        guard let pin = session.pin, !isDraggingPin, !session.routeActive else { return }
        try? await Task.sleep(nanoseconds: 450_000_000)
        guard !Task.isCancelled else { return }
        let placemarks = try? await CLGeocoder().reverseGeocodeLocation(
            CLLocation(latitude: pin.latitude, longitude: pin.longitude)
        )
        guard !Task.isCancelled else { return }
        pinAddress = placemarks?.first.flatMap(Format.address)
    }

    private func choose(_ coordinate: CLLocationCoordinate2D, name: String?) {
        if session.isLocked {
            showToast("Locked. Tap the lock to unlock.", icon: "lock.fill")
        } else {
            session.pin = coordinate
            pinPlaceName = name
        }
        pinSelected = false
        searchText = ""
        search.query = ""
        searchFocused = false
        focus(on: coordinate)
    }

    private func focus(on coordinate: CLLocationCoordinate2D) {
        withAnimation(.easeInOut(duration: 0.35)) {
            position = .region(MKCoordinateRegion(center: coordinate, latitudinalMeters: 1200, longitudinalMeters: 1200))
        }
    }

    private func submitSearch() {
        if let coordinate = Format.parseCoordinate(searchText) {
            choose(coordinate, name: nil)
        } else if let first = search.results.first {
            select(completion: first)
        } else {
            searchFocused = false
        }
    }

    private func select(completion: MKLocalSearchCompletion) {
        Task {
            let request = MKLocalSearch.Request(completion: completion)
            guard let response = try? await MKLocalSearch(request: request).start(),
                  let item = response.mapItems.first else {
                session.lastError = "Couldn’t find that place. Check your internet connection."
                return
            }
            choose(item.placemark.coordinate, name: item.name ?? completion.title)
        }
    }

    /// Star tapped: un-save if already saved, otherwise ask for a name first.
    private func askToSave(_ coordinate: CLLocationCoordinate2D, suggested: String?) {
        UISelectionFeedbackGenerator().selectionChanged()
        if session.isFavorite(coordinate) {
            session.toggleFavorite(name: "", coordinate: coordinate)
            showToast("Removed from Places", icon: "star.slash")
            return
        }
        let trimmed = suggested?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        let usable = !trimmed.isEmpty && Format.parseCoordinate(trimmed) == nil
        saveName = usable ? trimmed : ""
        saveTarget = coordinate
    }

    private func confirmSave() {
        guard let target = saveTarget else { return }
        let name = saveName.trimmingCharacters(in: .whitespacesAndNewlines)
        session.addFavorite(name: name, coordinate: target)
        if let pin = session.pin, SpoofSession.distance(pin, target) < 3, !name.isEmpty {
            pinPlaceName = name
        }
        if let sim = session.simulated, SpoofSession.distance(sim, target) < 3, !name.isEmpty {
            session.simulatedLabel = name
        }
        saveTarget = nil
        UINotificationFeedbackGenerator().notificationOccurred(.success)
        showToast(name.isEmpty ? "Saved" : "Saved as \(name)", icon: "star.fill")
    }

    private func showToast(_ text: String, icon: String = "checkmark") {
        toastIcon = icon
        toast = text
        Task {
            try? await Task.sleep(nanoseconds: 1_600_000_000)
            if toast == text { toast = nil }
        }
    }

    /// Centers on the spoofed fix while spoofing, otherwise the real GPS.
    private func goToCurrentLocation() {
        let meters: CLLocationDistance = 900
        withAnimation(.easeInOut(duration: 0.35)) {
            if session.isSpoofing, let sim = session.simulated {
                position = .region(MKCoordinateRegion(center: sim, latitudinalMeters: meters, longitudinalMeters: meters))
            } else if let real = session.realCoordinate {
                position = .region(MKCoordinateRegion(center: real, latitudinalMeters: meters, longitudinalMeters: meters))
            } else {
                position = .userLocation(followsHeading: false, fallback: .automatic)
            }
        }
    }

    /// Travel to the pin along real roads, hands-free. Starts from the spoofed spot,
    /// or your real location if you're not spoofing yet. Straight line if no road.
    private func travelToPin(_ pin: CLLocationCoordinate2D, mode: TravelMode) {
        guard let start = session.simulated ?? session.realCoordinate else {
            session.lastError = "Waypoint can’t see your real location yet. Allow Location access for Waypoint, or Teleport somewhere first."
            return
        }
        guard SpoofSession.distance(start, pin) > 5 else {
            showToast("You’re already there")
            return
        }
        session.travelMode = mode
        routingMode = mode
        UIImpactFeedbackGenerator(style: .light).impactOccurred()
        let name = pinPlaceName
        Task {
            let route = await RouteBuilder.smartRoute(from: start, to: pin, mode: mode)
            routingMode = nil
            startTrip(route.points, kind: route.kind, mode: mode, name: name)
        }
    }

    private func startTrip(_ path: [CLLocationCoordinate2D], kind: RouteBuilder.RouteKind, mode: TravelMode, name: String?) {
        switch kind {
        case .roads: break
        case .joinedNearestRoad: showToast("Joined the nearest road", icon: "road.lanes")
        case .straightLine: showToast("No roads nearby, going straight", icon: "arrow.up.right")
        }
        UIImpactFeedbackGenerator(style: .light).impactOccurred()
        session.travelMode = mode
        routeCoords = path
        session.followRoute(path, loop: false, pairing: pairing)
        if let name { session.simulatedLabel = "To \(name)" }
    }

    private func buildRoadRoute() {
        guard let start = routeStart ?? session.simulated ?? session.realCoordinate else {
            session.lastError = "Waypoint can’t see your current location yet. Type a From place instead."
            return
        }
        guard let end = routeEnd ?? session.pin else {
            session.lastError = "Type where you want to go in the To box."
            return
        }
        guard SpoofSession.distance(start, end) > 5 else {
            session.lastError = "From and To are the same place."
            return
        }
        isRouting = true
        Task {
            let route = await RouteBuilder.smartRoute(from: start, to: end, mode: session.travelMode)
            routeCoords = route.points
            switch route.kind {
            case .roads: break
            case .joinedNearestRoad: showToast("Joined the nearest road", icon: "road.lanes")
            case .straightLine: showToast("No roads nearby, straight line", icon: "arrow.up.right")
            }
            isRouting = false
        }
    }

    private func playRoute() {
        let path = routeCoords.isEmpty ? drawnPath : routeCoords
        guard path.count >= 2 else {
            session.lastError = "Find or draw a route first."
            return
        }
        showRouteSheet = false
        session.followRoute(path, loop: routeLoop, pairing: pairing)
        if let routeEndName, !routeCoords.isEmpty { session.simulatedLabel = "To \(routeEndName)" }
        if let first = path.first { focus(on: first) }
    }

    private func importGPX(_ url: URL) {
        do {
            let coords = try GPXCodec.parse(url)
            routeCoords = RouteBuilder.sample(coordinates: coords, every: 10)
            if let first = coords.first {
                session.pin = first
                pinPlaceName = "GPX start"
                position = .region(MKCoordinateRegion(center: first, latitudinalMeters: 2000, longitudinalMeters: 2000))
            }
            showRouteSheet = true
        } catch {
            session.lastError = error.localizedDescription
        }
    }

    private func exportGPX() {
        let path = routeCoords.isEmpty ? drawnPath : routeCoords
        guard !path.isEmpty else {
            session.lastError = "Nothing to export."
            return
        }
        let gpx = GPXCodec.export(path, name: "Waypoint Route")
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("Waypoint-Route.gpx")
        do {
            try gpx.data(using: .utf8)?.write(to: url)
            let av = UIActivityViewController(activityItems: [url], applicationActivities: nil)
            if let scene = UIApplication.shared.connectedScenes.first as? UIWindowScene,
               var top = scene.windows.first(where: { $0.isKeyWindow })?.rootViewController {
                while let presented = top.presentedViewController { top = presented }
                top.present(av, animated: true)
            }
        } catch {
            session.lastError = error.localizedDescription
        }
    }
}

// MARK: - LocalDevVPN status

@MainActor
final class TunnelWatcher: ObservableObject {
    @Published private(set) var connected = LocalDevVPN.isConnected
    private var timer: Timer?
    private var observer: NSObjectProtocol?

    init() {
        observer = NotificationCenter.default.addObserver(forName: .NEVPNStatusDidChange, object: nil, queue: .main) { [weak self] _ in
            Task { @MainActor in self?.refresh() }
        }
        timer = Timer.scheduledTimer(withTimeInterval: 2, repeats: true) { [weak self] _ in
            Task { @MainActor in self?.refresh() }
        }
    }

    func refresh() {
        let value = LocalDevVPN.isConnected
        if value != connected { connected = value }
    }
}

// MARK: - Search

@MainActor
final class PlaceSearchCompleter: NSObject, ObservableObject, MKLocalSearchCompleterDelegate {
    @Published var results: [MKLocalSearchCompletion] = []
    private let completer = MKLocalSearchCompleter()

    var query: String = "" {
        didSet {
            if query.isEmpty {
                results = []
            } else {
                completer.queryFragment = query
            }
        }
    }

    override init() {
        super.init()
        completer.delegate = self
        completer.resultTypes = [.address, .pointOfInterest]
    }

    nonisolated func completerDidUpdateResults(_ completer: MKLocalSearchCompleter) {
        let items = completer.results
        Task { @MainActor in
            guard !self.query.isEmpty else { return }
            self.results = items
        }
    }

    nonisolated func completer(_ completer: MKLocalSearchCompleter, didFailWithError error: Error) {
        Task { @MainActor in self.results = [] }
    }
}
