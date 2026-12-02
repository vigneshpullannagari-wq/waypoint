import MapKit
import SwiftUI

struct MapHomeView: View {
    @EnvironmentObject private var session: SpoofSession
    @EnvironmentObject private var pairing: PairingStore

    @StateObject private var search = PlaceSearchCompleter()
    @State private var position: MapCameraPosition = .userLocation(fallback: .automatic)
    @State private var searchText = ""
    @FocusState private var searchFocused: Bool

    // Routes
    @State private var routeStart: CLLocationCoordinate2D?
    @State private var routeEnd: CLLocationCoordinate2D?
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
    /// Set when the pin comes from search / a named place so the card keeps the title.
    @State private var pinPlaceName: String?
    @State private var pinAddress: String?

    // Sheets
    @State private var showSettings = false
    @State private var showPlaces = false
    @State private var showRouteSheet = false
    @State private var showGPXImporter = false

    // Naming a place before saving it
    @State private var saveTarget: CLLocationCoordinate2D?
    @State private var saveName = ""
    @State private var toast: String?
    @State private var toastIcon = "star.fill"

    private let cardShape = RoundedRectangle(cornerRadius: 28, style: .continuous)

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

    var body: some View {
        // Keep Map inside the safe layout bounds so MapProxy.convert matches
        // finger position. Ignoring the safe area makes the tiles full-bleed but
        // shifts convert() upward by ~status-bar height.
        MapReader { proxy in
            Map(position: $position) {
                UserAnnotation()

                if routeCoords.count > 1 {
                    MapPolyline(coordinates: routeCoords)
                        .stroke(LocusTheme.accent.opacity(0.85), lineWidth: 5)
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
                        SpoofDot(active: session.isSpoofing)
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
                    showToast("Locked here. Tap 🔒 to unlock.", icon: "lock.fill")
                    return
                }
                pinSelected = false
                placePin(at: point, proxy: proxy)
            }
        }
        .background(Color.black.ignoresSafeArea())
        // Overlays size to their content, so the empty map stays tappable.
        .overlay(alignment: .top) { topChrome }
        .overlay(alignment: .bottom) { bottomChrome }
        .onAppear {
            session.startLocationUpdates()
        }
        .onChange(of: session.pin?.latitude) { _, newValue in
            if newValue == nil { pinSelected = false }
        }
        .task(id: pinKey) {
            await reverseGeocodePin()
        }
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
        .sheet(isPresented: $showPlaces, onDismiss: focusOnPin) {
            PlacesView()
        }
        .sheet(isPresented: $showRouteSheet) {
            RoutePlannerSheet(
                start: $routeStart,
                end: $routeEnd,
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
                    routeStart = nil
                    routeEnd = nil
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
            Text("It will appear under Places so you can jump back any time.")
        }
        .overlay(alignment: .center) {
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
        .animation(.spring(response: 0.3, dampingFraction: 0.85), value: toast)
    }

    // MARK: - Top

    private var topChrome: some View {
        VStack(spacing: 10) {
            StatusBarView()
            searchBar
            if searchFocused || !searchText.isEmpty {
                searchResults
            } else {
                mapButtons
                    .frame(maxWidth: .infinity, alignment: .trailing)
            }
        }
        .padding(.horizontal, 16)
        .safeAreaPadding(.top, 8)
    }

    private var searchBar: some View {
        HStack(spacing: 10) {
            Image(systemName: "magnifyingglass")
                .foregroundStyle(.secondary)
            TextField("Search a place or paste coordinates", text: $searchText)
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
                        .foregroundStyle(.secondary)
                }
                .buttonStyle(.plain)
                .accessibilityLabel("Clear and close search")
            }
        }
        .padding(12)
        .locusGlass(.regular, in: RoundedRectangle(cornerRadius: 16, style: .continuous))
        .contentShape(RoundedRectangle(cornerRadius: 16, style: .continuous))
    }

    @ViewBuilder
    private var searchResults: some View {
        let coordinate = Format.parseCoordinate(searchText)
        let recents = searchText.isEmpty ? Array(session.recents.prefix(4)) : []
        let completions = Array(search.results.prefix(5))

        if coordinate != nil || !recents.isEmpty || !completions.isEmpty {
            VStack(alignment: .leading, spacing: 0) {
                if let coordinate {
                    resultRow(icon: "scope", title: "Go to coordinates", subtitle: Format.coordinate(coordinate)) {
                        choose(coordinate, name: nil)
                    }
                }
                if !recents.isEmpty {
                    Text("RECENT")
                        .font(.caption2.weight(.semibold))
                        .foregroundStyle(.secondary)
                        .padding(.horizontal, 14)
                        .padding(.top, 10)
                        .padding(.bottom, 2)
                    ForEach(recents) { place in
                        resultRow(icon: "clock", title: place.name, subtitle: nil) {
                            choose(place.coordinate, name: place.name)
                        }
                    }
                }
                ForEach(completions, id: \.self) { item in
                    resultRow(icon: "mappin.circle", title: item.title, subtitle: item.subtitle.isEmpty ? nil : item.subtitle) {
                        select(completion: item)
                    }
                }
            }
            .padding(.vertical, 4)
            .locusGlass(.regular, in: RoundedRectangle(cornerRadius: 16, style: .continuous))
            .contentShape(RoundedRectangle(cornerRadius: 16, style: .continuous))
        }
    }

    private func resultRow(icon: String, title: String, subtitle: String?, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            HStack(spacing: 12) {
                Image(systemName: icon)
                    .foregroundStyle(LocusTheme.accent)
                    .frame(width: 22)
                VStack(alignment: .leading, spacing: 2) {
                    Text(title)
                        .font(.subheadline.weight(.semibold))
                        .foregroundStyle(.primary)
                        .lineLimit(1)
                    if let subtitle {
                        Text(subtitle)
                            .font(.caption)
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                    }
                }
                Spacer(minLength: 0)
            }
            .padding(.horizontal, 14)
            .padding(.vertical, 9)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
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
                Image(systemName: "square.3.layers.3d")
                    .font(.body.weight(.semibold))
                    .frame(width: 46, height: 46)
                    .contentShape(Rectangle())
            }
            .accessibilityLabel("Map style")

            Divider().frame(width: 28).opacity(0.5)

            Button {
                searchFocused = false
                goToCurrentLocation()
            } label: {
                Image(systemName: session.isSpoofing ? "location.north.circle.fill" : "location.fill")
                    .font(.body.weight(.semibold))
                    .frame(width: 46, height: 46)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel(session.isSpoofing ? "Show spoofed location" : "Show my location")
        }
        .foregroundStyle(.primary)
        .locusGlass(.regular, in: Capsule())
        .contentShape(Capsule())
    }

    // MARK: - Bottom

    private var bottomChrome: some View {
        VStack(spacing: 12) {
            if session.joystickActive {
                HStack(alignment: .bottom, spacing: 10) {
                    VStack(alignment: .trailing, spacing: 8) {
                        Button {
                            session.holdDirection.toggle()
                            UISelectionFeedbackGenerator().selectionChanged()
                        } label: {
                            Label("Auto-walk", systemImage: session.holdDirection ? "checkmark.circle.fill" : "circle")
                                .font(.caption.weight(.semibold))
                                .foregroundStyle(session.holdDirection ? Color.black : Color.primary)
                                .padding(.horizontal, 12)
                                .frame(height: 34)
                                .background(Capsule().fill(session.holdDirection ? LocusTheme.accentSecondary : Color.clear))
                                .locusGlass(.regular, in: Capsule())
                                .contentShape(Capsule())
                        }
                        .buttonStyle(.plain)
                        .accessibilityHint("When on, you keep moving after you let go of the stick")

                        if hypot(session.heldVector.dx, session.heldVector.dy) > 0.08 {
                            Button {
                                session.clearHeldDirection()
                                UIImpactFeedbackGenerator(style: .rigid).impactOccurred()
                            } label: {
                                Label("Stop walking", systemImage: "stop.fill")
                                    .font(.caption.weight(.bold))
                                    .foregroundStyle(.white)
                                    .padding(.horizontal, 12)
                                    .frame(height: 34)
                                    .background(Capsule().fill(LocusTheme.danger))
                                    .contentShape(Capsule())
                            }
                            .buttonStyle(.plain)
                            .transition(.opacity)
                        }
                    }
                    JoystickPad(held: session.heldVector) { vector in
                        session.updateJoystick(vector: vector)
                    }
                    .frame(width: 148, height: 148)
                }
                .frame(maxWidth: .infinity, alignment: .trailing)
                .transition(.scale(scale: 0.85).combined(with: .opacity))
                .animation(.easeInOut(duration: 0.2), value: session.heldVector.dx)
            }

            VStack(spacing: 0) {
                cardContent
                    .padding(16)
                Divider().opacity(0.4)
                tabBar
                    .padding(.horizontal, 6)
                    .padding(.vertical, 4)
            }
            .locusGlass(.regular, in: cardShape)
            // Whole card absorbs taps so near-misses don't fall through to the map.
            .contentShape(cardShape)
        }
        .padding(.horizontal, 12)
        .padding(.bottom, 6)
        .animation(.spring(response: 0.32, dampingFraction: 0.86), value: session.joystickActive)
        .animation(.spring(response: 0.32, dampingFraction: 0.86), value: showsLiveCard)
        .animation(.spring(response: 0.32, dampingFraction: 0.86), value: drawMode)
    }

    @ViewBuilder
    private var cardContent: some View {
        if drawMode {
            drawingCard
        } else if session.waitingForDataOff {
            mobileDataCard
        } else if showsLiveCard {
            liveCard
        } else if let pin = session.pin {
            pinCard(pin)
        } else {
            emptyCard
        }
    }

    private var mobileDataCard: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack(spacing: 12) {
                IconBadge(systemName: "antenna.radiowaves.left.and.right.slash", tint: LocusTheme.statusWarn)
                VStack(alignment: .leading, spacing: 2) {
                    Text("Turn off Mobile Data for a moment")
                        .font(.headline)
                    Text("iOS only lets Waypoint start without mobile data. You can turn it back on right after.")
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                }
                Spacer(minLength: 0)
            }
            VStack(alignment: .leading, spacing: 8) {
                StepLine(number: 1, text: "Keep LocalDevVPN connected (turn it on first).")
                StepLine(number: 2, text: "Open Control Center → turn off Mobile Data, or turn on Airplane Mode.")
                StepLine(number: 3, text: "Waypoint connects by itself. Then turn Mobile Data back on.")
            }
            HStack(spacing: 10) {
                ProgressView()
                Text("Waiting for Mobile Data to turn off…")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                Spacer(minLength: 0)
                Button("Cancel") { session.cancelWaitingForDataOff() }
                    .font(.subheadline.weight(.semibold))
                    .buttonStyle(.bordered)
                    .controlSize(.small)
            }
        }
    }

    private var emptyCard: some View {
        HStack(spacing: 12) {
            IconBadge(systemName: "hand.tap.fill", tint: LocusTheme.accent)
            VStack(alignment: .leading, spacing: 2) {
                Text("Pick a place")
                    .font(.headline)
                Text("Tap the map, search, or open Places.")
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
            }
            Spacer(minLength: 0)
        }
    }

    private func pinCard(_ pin: CLLocationCoordinate2D) -> some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack(alignment: .top, spacing: 12) {
                IconBadge(systemName: "mappin", tint: LocusTheme.accentSecondary)
                VStack(alignment: .leading, spacing: 3) {
                    Text(pinPlaceName ?? "Dropped pin")
                        .font(.headline)
                        .lineLimit(1)
                    Text(pinAddress ?? "Looking up address…")
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                    Text(Format.coordinate(pin))
                        .font(.caption.monospaced())
                        .foregroundStyle(.tertiary)
                }
                Spacer(minLength: 0)
                Button {
                    withAnimation { clearPin() }
                } label: {
                    Image(systemName: "xmark")
                        .font(.caption.weight(.bold))
                        .foregroundStyle(.secondary)
                        .frame(width: 28, height: 28)
                        .background(Circle().fill(Color.primary.opacity(0.08)))
                }
                .buttonStyle(.plain)
                .accessibilityLabel("Remove pin")
            }

            HStack(spacing: 10) {
                PrimaryButton(title: session.isBusy ? "Connecting…" : "Teleport", systemImage: "location.north.fill") {
                    UIImpactFeedbackGenerator(style: .medium).impactOccurred()
                    session.teleport(to: pin, name: pinPlaceName, pairing: pairing)
                }
                .disabled(session.isBusy)

                SquareButton(
                    systemName: session.isFavorite(pin) ? "star.fill" : "star",
                    tint: session.isFavorite(pin) ? LocusTheme.statusWarn : nil,
                    label: session.isFavorite(pin) ? "Remove from Places" : "Save to Places"
                ) {
                    askToSave(pin, suggested: pinPlaceName ?? pinAddress)
                }

                SquareButton(systemName: "arrow.triangle.turn.up.right.diamond.fill", label: "Route here") {
                    routeEnd = pin
                    showRouteSheet = true
                }

                SquareButton(systemName: "doc.on.doc", label: "Copy coordinates") {
                    UIPasteboard.general.string = Format.coordinate(pin)
                    UINotificationFeedbackGenerator().notificationOccurred(.success)
                }
            }

            VStack(alignment: .leading, spacing: 6) {
                Text("Or travel there from where you are")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                travelOptions(to: pin)
            }
            .disabled(session.isBusy)
        }
    }

    private var liveTitle: String {
        if session.status == .connecting { return "Connecting…" }
        if case .reconnecting = session.status { return "Reconnecting…" }
        if session.status.isDropped { return "Connection lost" }
        if session.isLocked { return "Locked" }
        if session.routeActive { return session.routePaused ? "Route paused" : "Following route" }
        if session.joystickActive { return "Joystick" }
        return "Spoofing"
    }

    private var liveColor: Color {
        switch session.status {
        case .active: return LocusTheme.statusGood
        case .dropped: return LocusTheme.statusBad
        default: return LocusTheme.statusWarn
        }
    }

    /// The pin is just the spoof marker (so we don't draw two markers on one spot).
    private var pinMatchesSimulated: Bool {
        guard let pin = session.pin, let sim = session.simulated else { return false }
        return SpoofSession.distance(pin, sim) < 3
    }

    private var liveCard: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack(spacing: 12) {
                ZStack {
                    Circle().fill(liveColor.opacity(0.18)).frame(width: 40, height: 40)
                    Circle().fill(liveColor).frame(width: 12, height: 12)
                        .shadow(color: liveColor.opacity(0.8), radius: 5)
                }
                VStack(alignment: .leading, spacing: 3) {
                    Text(liveTitle)
                        .font(.headline)
                    Text(session.simulatedLabel ?? session.simulated.map(Format.coordinate) ?? "—")
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                }
                Spacer(minLength: 0)
                if session.isSpoofing {
                    Button {
                        if session.isLocked {
                            session.unlock()
                            showToast("Unlocked", icon: "lock.open.fill")
                        } else {
                            session.lock()
                            if session.isLocked { showToast("Locked here", icon: "lock.fill") }
                        }
                        UISelectionFeedbackGenerator().selectionChanged()
                    } label: {
                        Image(systemName: session.isLocked ? "lock.fill" : "lock.open")
                            .font(.body.weight(.semibold))
                            .foregroundStyle(session.isLocked ? Color.black : Color.primary)
                            .frame(width: 40, height: 40)
                            .background(Circle().fill(session.isLocked ? LocusTheme.accent : Color.primary.opacity(0.08)))
                            .contentShape(Circle())
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel(session.isLocked ? "Unlock location" : "Lock location here")
                }
                if let sim = session.simulated {
                    Button {
                        askToSave(sim, suggested: session.simulatedLabel)
                    } label: {
                        Image(systemName: session.isFavorite(sim) ? "star.fill" : "star")
                            .font(.body.weight(.semibold))
                            .foregroundStyle(session.isFavorite(sim) ? LocusTheme.statusWarn : Color.primary)
                            .frame(width: 40, height: 40)
                            .background(Circle().fill(Color.primary.opacity(0.08)))
                            .contentShape(Circle())
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel(session.isFavorite(sim) ? "Remove from Places" : "Save this spot to Places")
                }
                Button {
                    UIImpactFeedbackGenerator(style: .rigid).impactOccurred()
                    session.stop(pairing: pairing)
                } label: {
                    Text("Stop")
                        .font(.subheadline.weight(.bold))
                        .foregroundStyle(.white)
                        .padding(.horizontal, 18)
                        .padding(.vertical, 10)
                        .background(Capsule().fill(LocusTheme.danger))
                        .contentShape(Capsule())
                }
                .buttonStyle(.plain)
                .accessibilityHint("Return to your real location")
            }

            if session.dataCanComeBack {
                Button {
                    session.dataCanComeBack = false
                } label: {
                    HStack(spacing: 8) {
                        Image(systemName: "checkmark.circle.fill")
                            .foregroundStyle(LocusTheme.statusGood)
                        Text("Connected. You can turn Mobile Data back on.")
                            .font(.subheadline.weight(.semibold))
                            .foregroundStyle(.primary)
                        Spacer(minLength: 0)
                        Image(systemName: "xmark")
                            .font(.caption.weight(.bold))
                            .foregroundStyle(.secondary)
                    }
                    .padding(10)
                    .background(RoundedRectangle(cornerRadius: 12, style: .continuous).fill(LocusTheme.statusGood.opacity(0.14)))
                }
                .buttonStyle(.plain)
            } else if session.status.isDropped && session.cellularOnly {
                Label("To reconnect, turn off Mobile Data for a moment. Waypoint reconnects by itself, then you can turn it back on.", systemImage: "antenna.radiowaves.left.and.right.slash")
                    .font(.caption)
                    .foregroundStyle(LocusTheme.statusWarn)
            }

            if session.routeActive {
                VStack(alignment: .leading, spacing: 8) {
                    ProgressView(value: session.routeProgress)
                        .tint(LocusTheme.accent)
                    HStack {
                        Text("\(Format.distance(session.routeRemainingMeters)) left · \(Format.duration(session.routeRemainingMeters / max(0.1, session.travelMode.baseSpeed * session.speedFactor)))")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                        Spacer()
                        Button(session.routePaused ? "Resume" : "Pause") {
                            session.toggleRoutePause()
                        }
                        .font(.caption.weight(.semibold))
                        .buttonStyle(.bordered)
                        .controlSize(.small)
                        .tint(LocusTheme.accent)
                    }
                }
            }

            if session.isLocked {
                Label("Stays here until you unlock. If the connection drops, it’s put back when you open Waypoint.", systemImage: "lock.fill")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            } else {
                if let pin = session.pin, !pinMatchesSimulated, !session.routeActive, !session.joystickActive {
                    VStack(spacing: 10) {
                        PrimaryButton(title: "Jump to pin", systemImage: "location.north.fill") {
                            session.teleport(to: pin, name: pinPlaceName, pairing: pairing)
                        }
                        travelOptions(to: pin)
                    }
                    .disabled(session.isBusy)
                }

                movementRow
            }
        }
    }

    /// Walk there / Cycle there / Drive there.
    private func travelOptions(to pin: CLLocationCoordinate2D) -> some View {
        HStack(spacing: 8) {
            ForEach([TravelMode.walk, .cycle, .drive]) { mode in
                TravelChoice(
                    mode: mode,
                    speedKmh: mode.baseSpeed * session.speedFactor * 3.6,
                    isLoading: routingMode == mode
                ) {
                    travelToPin(pin, mode: mode)
                }
                .disabled(routingMode != nil)
            }
        }
    }

    /// Travel to the pin along real roads, hands-free. Starts from the spoofed spot,
    /// or from your real location if you're not spoofing yet. Falls back to a straight
    /// line if Apple Maps finds no road.
    private func travelToPin(_ pin: CLLocationCoordinate2D, mode: TravelMode) {
        guard let start = session.simulated ?? session.realCoordinate else {
            session.lastError = "Waypoint can’t see your real location yet. Allow Location access for Waypoint, or Teleport somewhere first."
            return
        }
        guard SpoofSession.distance(start, pin) > 5 else {
            showToast("You’re already there", icon: "checkmark")
            return
        }
        session.travelMode = mode
        routingMode = mode
        UIImpactFeedbackGenerator(style: .light).impactOccurred()
        Task {
            var path: [CLLocationCoordinate2D]
            do {
                path = try await RouteBuilder.roadRoute(from: start, to: pin, mode: mode)
            } catch {
                path = RouteBuilder.sample(coordinates: [start, pin], every: 10)
                showToast("No road found, going straight", icon: "arrow.up.right")
            }
            if let first = path.first, SpoofSession.distance(first, start) > 3 {
                path.insert(start, at: 0)
            }
            if let last = path.last, SpoofSession.distance(last, pin) > 3 {
                path.append(pin)
            }
            routingMode = nil
            routeCoords = path
            session.followRoute(path, loop: false, pairing: pairing)
        }
    }

    private var movementRow: some View {
        HStack(spacing: 6) {
            ForEach(TravelMode.allCases) { mode in
                let selected = session.travelMode == mode
                Button {
                    session.travelMode = mode
                    UISelectionFeedbackGenerator().selectionChanged()
                } label: {
                    Image(systemName: mode.icon)
                        .font(.subheadline.weight(.semibold))
                        .foregroundStyle(selected ? Color.black : Color.primary)
                        .frame(width: 40, height: 34)
                        .background(Capsule().fill(selected ? LocusTheme.accent : Color.primary.opacity(0.08)))
                        .contentShape(Capsule())
                }
                .buttonStyle(.plain)
                .accessibilityLabel(mode.title)
            }
            Spacer(minLength: 4)
            Menu {
                ForEach([0.5, 0.75, 1.0, 1.5, 2.0, 3.0], id: \.self) { factor in
                    Button {
                        session.speedFactor = factor
                    } label: {
                        Text(String(format: "%.0f km/h  (×%g)", session.travelMode.baseSpeed * factor * 3.6, factor))
                    }
                }
            } label: {
                HStack(spacing: 4) {
                    Image(systemName: "speedometer")
                    Text(String(format: "%.0f km/h", session.currentSpeedKmh))
                        .monospacedDigit()
                }
                .font(.caption.weight(.semibold))
                .foregroundStyle(.primary)
                .padding(.horizontal, 10)
                .frame(height: 34)
                .background(Capsule().fill(Color.primary.opacity(0.08)))
            }
            .accessibilityLabel("Speed")
        }
    }

    private var drawingCard: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack(spacing: 12) {
                IconBadge(systemName: "pencil.tip", tint: LocusTheme.accentSecondary)
                VStack(alignment: .leading, spacing: 2) {
                    Text("Draw a path")
                        .font(.headline)
                    Text(drawnPath.isEmpty ? "Tap the map to add points." : "\(drawnPath.count) points · \(Format.distance(SpoofSession.length(of: drawnPath)))")
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                }
                Spacer(minLength: 0)
            }
            HStack(spacing: 10) {
                SquareButton(systemName: "arrow.uturn.backward", label: "Undo last point") {
                    _ = drawnPath.popLast()
                }
                .disabled(drawnPath.isEmpty)
                SquareButton(systemName: "xmark", label: "Cancel drawing") {
                    drawnPath.removeAll()
                    drawMode = false
                }
                PrimaryButton(title: "Use path", systemImage: "checkmark") {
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
            BarTab(title: "Routes", systemName: "point.topleft.down.to.point.bottomright.curvepath") { showRouteSheet = true }
            BarTab(
                title: "Joystick",
                systemName: "dot.circle.and.hand.point.up.left.fill",
                active: session.joystickActive
            ) {
                UIImpactFeedbackGenerator(style: .light).impactOccurred()
                if session.joystickActive {
                    session.stopJoystick()
                } else {
                    drawMode = false
                    session.startJoystick(pairing: pairing)
                }
            }
            BarTab(title: "Settings", systemName: "gearshape.fill") { showSettings = true }
        }
    }

    // MARK: - Actions

    private func suppressMapTapBriefly() {
        suppressNextMapTap = true
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.05) {
            suppressNextMapTap = false
        }
    }

    /// Star tapped: un-save if already saved, otherwise ask for a name first.
    private func askToSave(_ coordinate: CLLocationCoordinate2D, suggested: String?) {
        UISelectionFeedbackGenerator().selectionChanged()
        if session.isFavorite(coordinate) {
            session.toggleFavorite(name: "", coordinate: coordinate)
            showToast("Removed from Places")
            return
        }
        let trimmed = suggested?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        // Don't pre-fill "Looking up address…" / "No address here" / bare coordinates.
        let usable = !trimmed.isEmpty
            && trimmed != "No address here"
            && Format.parseCoordinate(trimmed) == nil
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
        showToast(name.isEmpty ? "Saved to Places" : "Saved as \(name)")
    }

    private func showToast(_ text: String, icon: String = "star.fill") {
        toastIcon = icon
        toast = text
        Task {
            try? await Task.sleep(nanoseconds: 1_600_000_000)
            if toast == text { toast = nil }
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

    /// Fills in a street address for the card. Skipped while moving so we
    /// don't hammer Apple's geocoder on every route step.
    private func reverseGeocodePin() async {
        pinAddress = nil
        guard let pin = session.pin,
              !isDraggingPin,
              !session.routeActive,
              !session.joystickActive else { return }
        try? await Task.sleep(nanoseconds: 450_000_000)
        guard !Task.isCancelled else { return }
        let placemarks = try? await CLGeocoder().reverseGeocodeLocation(
            CLLocation(latitude: pin.latitude, longitude: pin.longitude)
        )
        guard !Task.isCancelled else { return }
        pinAddress = placemarks?.first.flatMap(Format.address) ?? "No address here"
    }

    private func choose(_ coordinate: CLLocationCoordinate2D, name: String?) {
        session.pin = coordinate
        pinPlaceName = name
        pinSelected = false
        searchText = ""
        search.query = ""
        searchFocused = false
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

    /// After picking from Places, bring the pin into view.
    private func focusOnPin() {
        guard let target = session.pin ?? session.simulated else { return }
        withAnimation(.easeInOut(duration: 0.35)) {
            position = .region(MKCoordinateRegion(center: target, latitudinalMeters: 1200, longitudinalMeters: 1200))
        }
    }

    /// Centers on the spoofed fix while spoofing, otherwise the real GPS —
    /// never the leftover teleport pin (`.automatic` would frame that marker).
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

    private func buildRoadRoute() {
        guard let start = routeStart ?? session.simulated ?? session.realCoordinate,
              let end = routeEnd ?? session.pin else {
            session.lastError = "Drop a pin for where the route should end."
            return
        }
        guard SpoofSession.distance(start, end) > 5 else {
            session.lastError = "Start and end are the same spot. Drop the pin somewhere else."
            return
        }
        isRouting = true
        Task {
            do {
                let coords = try await RouteBuilder.roadRoute(from: start, to: end, mode: session.travelMode)
                routeCoords = coords
                isRouting = false
            } catch {
                isRouting = false
                session.lastError = "No route found: \(error.localizedDescription)"
            }
        }
    }

    private func playRoute() {
        let path = routeCoords.isEmpty ? drawnPath : routeCoords
        guard path.count >= 2 else {
            session.lastError = "Build or draw a route first."
            return
        }
        showRouteSheet = false
        session.followRoute(path, loop: routeLoop, pairing: pairing)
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
               var top = scene.keyWindow?.rootViewController {
                while let presented = top.presentedViewController { top = presented }
                top.present(av, animated: true)
            }
        } catch {
            session.lastError = error.localizedDescription
        }
    }
}

private extension UIWindowScene {
    var keyWindow: UIWindow? { windows.first { $0.isKeyWindow } }
}

// MARK: - Small building blocks

/// Pulsing marker for the spoofed position.
struct SpoofDot: View {
    var active: Bool
    @State private var pulse = false

    var body: some View {
        ZStack {
            Circle()
                .fill(LocusTheme.accent.opacity(0.25))
                .frame(width: 46, height: 46)
                .scaleEffect(pulse ? 1.15 : 0.85)
                .opacity(active ? 1 : 0.4)
            Circle()
                .fill(LocusTheme.accent)
                .frame(width: 16, height: 16)
                .overlay(Circle().stroke(.white, lineWidth: 2.5))
                .shadow(color: .black.opacity(0.3), radius: 3, y: 1)
        }
        .onAppear {
            withAnimation(.easeInOut(duration: 1.2).repeatForever(autoreverses: true)) {
                pulse = true
            }
        }
        .accessibilityLabel("Spoofed location")
    }
}

struct IconBadge: View {
    var systemName: String
    var tint: Color

    var body: some View {
        Image(systemName: systemName)
            .font(.body.weight(.semibold))
            .foregroundStyle(tint)
            .frame(width: 40, height: 40)
            .background(Circle().fill(tint.opacity(0.16)))
    }
}

struct PrimaryButton: View {
    var title: String
    var systemImage: String
    var action: () -> Void
    @Environment(\.isEnabled) var isEnabled

    var body: some View {
        Button(action: action) {
            Label(title, systemImage: systemImage)
                .font(.body.weight(.bold))
                .foregroundStyle(.black)
                .lineLimit(1)
                .frame(maxWidth: .infinity)
                .frame(height: 48)
                .background(Capsule().fill(LocusTheme.accent.opacity(isEnabled ? 1 : 0.45)))
                .contentShape(Capsule())
        }
        .buttonStyle(.plain)
    }
}

struct TravelChoice: View {
    var mode: TravelMode
    var speedKmh: Double
    var isLoading: Bool
    var action: () -> Void
    @Environment(\.isEnabled) var isEnabled

    private var title: String {
        switch mode {
        case .walk: return "Walk there"
        case .run: return "Run there"
        case .cycle: return "Cycle there"
        case .drive: return "Drive there"
        }
    }

    var body: some View {
        Button(action: action) {
            VStack(spacing: 3) {
                if isLoading {
                    ProgressView()
                        .frame(height: 22)
                } else {
                    Image(systemName: mode.icon)
                        .font(.body.weight(.semibold))
                        .frame(height: 22)
                }
                Text(title)
                    .font(.caption.weight(.semibold))
                    .lineLimit(1)
                    .minimumScaleFactor(0.8)
                Text(String(format: "%.0f km/h", speedKmh))
                    .font(.caption2)
                    .foregroundStyle(.secondary)
                    .monospacedDigit()
            }
            .foregroundStyle(Color.primary)
            .frame(maxWidth: .infinity)
            .padding(.vertical, 8)
            .background(RoundedRectangle(cornerRadius: 14, style: .continuous).fill(Color.primary.opacity(0.08)))
            .contentShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
            .opacity(isEnabled || isLoading ? 1 : 0.5)
        }
        .buttonStyle(.plain)
        .accessibilityLabel(title)
    }
}

struct StepLine: View {
    var number: Int
    var text: String

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 10) {
            Text("\(number)")
                .font(.caption.weight(.bold))
                .foregroundStyle(.black)
                .frame(width: 20, height: 20)
                .background(Circle().fill(LocusTheme.accent))
            Text(text)
                .font(.subheadline)
                .fixedSize(horizontal: false, vertical: true)
        }
    }
}

struct SecondaryButton: View {
    var title: String
    var systemImage: String
    var action: () -> Void
    @Environment(\.isEnabled) var isEnabled

    var body: some View {
        Button(action: action) {
            Label(title, systemImage: systemImage)
                .font(.body.weight(.semibold))
                .foregroundStyle(Color.primary)
                .lineLimit(1)
                .minimumScaleFactor(0.8)
                .frame(maxWidth: .infinity)
                .frame(height: 48)
                .background(Capsule().fill(Color.primary.opacity(0.1)))
                .contentShape(Capsule())
                .opacity(isEnabled ? 1 : 0.5)
        }
        .buttonStyle(.plain)
    }
}

struct SquareButton: View {
    var systemName: String
    var tint: Color? = nil
    var label: String
    var action: () -> Void
    @Environment(\.isEnabled) var isEnabled

    var body: some View {
        Button(action: action) {
            Image(systemName: systemName)
                .font(.body.weight(.semibold))
                .foregroundStyle(tint ?? Color.primary)
                .frame(width: 48, height: 48)
                .background(RoundedRectangle(cornerRadius: 14, style: .continuous).fill(Color.primary.opacity(0.08)))
                .contentShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
                .opacity(isEnabled ? 1 : 0.4)
        }
        .buttonStyle(.plain)
        .accessibilityLabel(label)
    }
}

struct BarTab: View {
    var title: String
    var systemName: String
    var active: Bool = false
    var action: () -> Void

    var body: some View {
        Button(action: action) {
            VStack(spacing: 3) {
                Image(systemName: systemName)
                    .font(.body.weight(.semibold))
                    .frame(height: 22)
                Text(title)
                    .font(.caption2.weight(.medium))
            }
            .foregroundStyle(active ? LocusTheme.accent : Color.secondary)
            .frame(maxWidth: .infinity)
            .padding(.vertical, 6)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }
}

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
