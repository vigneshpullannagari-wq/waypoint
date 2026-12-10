import CoreLocation
import MapKit
import SwiftUI

/// Type a From and a To (or pick current location / saved / pin), choose Walk or
/// Drive, Start. Extras (draw, GPX, repeat) tucked below.
struct RoutePlannerSheet: View {
    @Binding var start: CLLocationCoordinate2D?
    @Binding var end: CLLocationCoordinate2D?
    @Binding var startName: String?
    @Binding var endName: String?
    @Binding var isRouting: Bool
    @Binding var loop: Bool
    var routeCoords: [CLLocationCoordinate2D]
    var onBuild: () -> Void
    var onPlay: () -> Void
    var onImportGPX: () -> Void
    var onExportGPX: () -> Void
    var onDraw: () -> Void
    /// Clears the drawn route line (not From / To).
    var onClear: () -> Void

    @EnvironmentObject var session: SpoofSession
    @Environment(\.dismiss) var dismiss

    private enum Field { case from, to }

    @StateObject private var fromSearch = PlaceSearchCompleter()
    @StateObject private var toSearch = PlaceSearchCompleter()
    @State private var fromText = ""
    @State private var toText = ""
    @State private var resolving = false
    /// Trip time from the traffic model (open roads, jams, signals).
    @State private var estimatedSeconds: TimeInterval?
    @FocusState private var focus: Field?

    private var hasRoute: Bool { routeCoords.count > 1 }

    private var routeLength: CLLocationDistance {
        SpoofSession.length(of: routeCoords)
    }

    private var metersPerSecond: Double {
        session.averageSpeed(for: session.travelMode)
    }

    private var fromPlaceholder: String {
        session.isSpoofing ? "Where you are now (spoofed)" : "Your current location"
    }

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(spacing: 16) {
                    endpointsCard

                    if let field = focus {
                        suggestions(for: field)
                    } else {
                        modePicker
                        if hasRoute {
                            summaryCard
                        } else {
                            PrimaryButton(title: isRouting || resolving ? "Finding a route…" : "Find route", systemImage: "arrow.triangle.turn.up.right.diamond.fill") {
                                onBuild()
                            }
                            .disabled(isRouting || resolving || end == nil)
                        }
                        extrasCard
                    }
                }
                .padding(.horizontal, 16)
                .padding(.top, 8)
                .padding(.bottom, 24)
                .animation(.easeInOut(duration: 0.2), value: focus)
            }
            .scrollDismissesKeyboard(.interactively)
            .background(Color(.systemGroupedBackground))
            .navigationTitle("Route")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("Done") { dismiss() }
                }
            }
            .onAppear {
                if end == nil, let pin = session.pin, pinIsNew(pin) {
                    end = pin
                    endName = "Dropped pin"
                }
                fromText = startName ?? start.map(Format.coordinate) ?? ""
                toText = endName ?? end.map(Format.coordinate) ?? ""
                if end == nil { focus = .to }
            }
        }
    }

    private func pinIsNew(_ pin: CLLocationCoordinate2D) -> Bool {
        guard let sim = session.simulated else { return true }
        return SpoofSession.distance(pin, sim) > 3
    }

    // MARK: From / To fields

    private var endpointsCard: some View {
        HStack(spacing: 12) {
            VStack(spacing: 4) {
                Circle().fill(LocusTheme.accent).frame(width: 10, height: 10)
                ForEach(0..<3, id: \.self) { _ in
                    Circle().fill(Color.secondary.opacity(0.4)).frame(width: 3, height: 3)
                }
                Image(systemName: "mappin")
                    .font(.footnote.weight(.bold))
                    .foregroundStyle(LocusTheme.danger)
            }
            .frame(width: 14)

            VStack(spacing: 0) {
                field(.from, text: $fromText, placeholder: fromPlaceholder)
                Divider().padding(.vertical, 8)
                field(.to, text: $toText, placeholder: "Search a place or address")
            }

            Button(action: swap) {
                Image(systemName: "arrow.up.arrow.down")
                    .font(.subheadline.weight(.bold))
                    .foregroundStyle(.primary)
                    .frame(width: 36, height: 36)
                    .background(Circle().fill(Color.primary.opacity(0.08)))
            }
            .buttonStyle(.plain)
            .accessibilityLabel("Swap From and To")
        }
        .padding(16)
        .background(RoundedRectangle(cornerRadius: 20, style: .continuous).fill(Color(.secondarySystemGroupedBackground)))
    }

    private func field(_ which: Field, text: Binding<String>, placeholder: String) -> some View {
        HStack(spacing: 8) {
            VStack(alignment: .leading, spacing: 2) {
                Text(which == .from ? "From" : "To")
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(.secondary)
                TextField(placeholder, text: text)
                    .font(.body.weight(.medium))
                    .textInputAutocapitalization(.words)
                    .autocorrectionDisabled()
                    .submitLabel(.search)
                    .focused($focus, equals: which)
                    .onChange(of: text.wrappedValue) { _, value in
                        guard focus == which else { return }
                        let query = Format.parseCoordinate(value) == nil ? value : ""
                        if which == .from { fromSearch.query = query } else { toSearch.query = query }
                    }
                    .onSubmit { submit(which) }
            }
            if focus == which && !text.wrappedValue.isEmpty {
                Button {
                    text.wrappedValue = ""
                } label: {
                    Image(systemName: "xmark.circle.fill")
                        .foregroundStyle(.tertiary)
                }
                .buttonStyle(.plain)
            }
        }
    }

    // MARK: Suggestions

    private func suggestions(for which: Field) -> some View {
        let typed = (which == .from ? fromText : toText).trimmingCharacters(in: .whitespaces)
        let completions = Array((which == .from ? fromSearch : toSearch).results.prefix(6))
        let matches = typed.isEmpty
            ? session.favorites
            : session.favorites.filter { $0.name.localizedCaseInsensitiveContains(typed) }
        let saved = Array(matches.prefix(4))
        let coordinate = Format.parseCoordinate(typed)

        return VStack(spacing: 0) {
            if let coordinate {
                ResultRow(icon: "scope", tint: LocusTheme.accent, title: "Use these coordinates", subtitle: Format.coordinate(coordinate)) {
                    set(which, coordinate: coordinate, name: Format.coordinate(coordinate))
                }
            }
            if which == .from {
                ResultRow(icon: "location.fill", tint: LocusTheme.accent, title: fromPlaceholder, subtitle: "Start from here") {
                    useCurrentLocationAsStart()
                }
            }
            if let pin = session.pin, pinIsNew(pin) {
                ResultRow(icon: "mappin", tint: LocusTheme.danger, title: "Dropped pin", subtitle: Format.coordinate(pin)) {
                    set(which, coordinate: pin, name: "Dropped pin")
                }
            }
            ForEach(saved) { place in
                ResultRow(icon: PlaceStyle.icon(for: place.name), tint: PlaceStyle.tint(for: place.name), title: place.name, subtitle: "Saved") {
                    set(which, coordinate: place.coordinate, name: place.name)
                }
            }
            ForEach(completions, id: \.self) { item in
                ResultRow(icon: "magnifyingglass", tint: .secondary, title: item.title, subtitle: item.subtitle.isEmpty ? nil : item.subtitle) {
                    resolve(item, for: which)
                }
            }
            if resolving {
                ProgressView().padding(12)
            }
        }
        .padding(.vertical, 6)
        .background(RoundedRectangle(cornerRadius: 20, style: .continuous).fill(Color(.secondarySystemGroupedBackground)))
    }

    private func useCurrentLocationAsStart() {
        onClear()
        start = nil
        startName = nil
        fromText = ""
        fromSearch.query = ""
        focus = end == nil ? .to : nil
        autoBuild()
    }

    private func set(_ which: Field, coordinate: CLLocationCoordinate2D, name: String) {
        onClear()  // old route line no longer matches
        if which == .from {
            start = coordinate
            startName = name
            fromText = name
            fromSearch.query = ""
        } else {
            end = coordinate
            endName = name
            toText = name
            toSearch.query = ""
        }
        UISelectionFeedbackGenerator().selectionChanged()
        // Move on to the next empty field, or find the route.
        if which == .from && end == nil {
            focus = .to
        } else {
            focus = nil
            autoBuild()
        }
    }

    private func resolve(_ item: MKLocalSearchCompletion, for which: Field) {
        resolving = true
        Task {
            let request = MKLocalSearch.Request(completion: item)
            let response = try? await MKLocalSearch(request: request).start()
            resolving = false
            guard let mapItem = response?.mapItems.first else {
                session.lastError = "Couldn’t find that place. Check your internet connection."
                return
            }
            set(which, coordinate: mapItem.placemark.coordinate, name: mapItem.name ?? item.title)
        }
    }

    private func submit(_ which: Field) {
        let typed = which == .from ? fromText : toText
        if let coordinate = Format.parseCoordinate(typed) {
            set(which, coordinate: coordinate, name: Format.coordinate(coordinate))
        } else if let first = (which == .from ? fromSearch : toSearch).results.first {
            resolve(first, for: which)
        } else if which == .from && typed.isEmpty {
            useCurrentLocationAsStart()
        }
    }

    private func swap() {
        guard let oldEnd = end else { return }
        let oldStart = start
        let oldStartName = startName
        let oldEndName = endName
        onClear()
        start = oldEnd
        startName = oldEndName
        end = oldStart
        endName = oldStart == nil ? nil : oldStartName
        fromText = startName ?? ""
        toText = endName ?? ""
        UISelectionFeedbackGenerator().selectionChanged()
        if end == nil {
            focus = .to
        } else {
            autoBuild()
        }
    }

    private func autoBuild() {
        guard end != nil else { return }
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.15) { onBuild() }
    }

    // MARK: Walk / Drive

    private var modePicker: some View {
        HStack(spacing: 10) {
            ForEach(TravelMode.allCases) { mode in
                let selected = session.travelMode == mode
                Button {
                    guard session.travelMode != mode else { return }
                    session.travelMode = mode
                    UISelectionFeedbackGenerator().selectionChanged()
                    if end != nil {
                        onClear()  // roads differ for walking vs driving
                        autoBuild()
                    }
                } label: {
                    VStack(spacing: 4) {
                        Image(systemName: mode.icon)
                            .font(.title3.weight(.semibold))
                        Text(mode.title)
                            .font(.subheadline.weight(.semibold))
                        Text(String(format: mode == .drive ? "~%.0f km/h with traffic" : "~%.0f km/h", session.averageSpeed(for: mode) * 3.6))
                            .font(.caption)
                            .foregroundStyle(selected ? Color.black.opacity(0.6) : Color.secondary)
                            .monospacedDigit()
                    }
                    .foregroundStyle(selected ? Color.black : Color.primary)
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 14)
                    .background(
                        RoundedRectangle(cornerRadius: 18, style: .continuous)
                            .fill(selected ? LocusTheme.accent : Color(.secondarySystemGroupedBackground))
                    )
                    .contentShape(RoundedRectangle(cornerRadius: 18, style: .continuous))
                }
                .buttonStyle(.plain)
            }
        }
    }

    // MARK: Route found

    private var summaryCard: some View {
        VStack(spacing: 14) {
            HStack(alignment: .firstTextBaseline) {
                Text(Format.duration(estimatedSeconds ?? routeLength / metersPerSecond))
                    .font(.title.weight(.bold))
                Text(Format.distance(routeLength))
                    .font(.headline)
                    .foregroundStyle(.secondary)
                Spacer()
            }
            Text("\(startName ?? "Current location") → \(endName ?? "Destination")")
                .font(.subheadline)
                .foregroundStyle(.secondary)
                .frame(maxWidth: .infinity, alignment: .leading)
                .lineLimit(2)

            Toggle(isOn: $loop) {
                Label("Repeat back and forth", systemImage: "repeat")
                    .font(.subheadline)
            }
            .tint(LocusTheme.accent)

            PrimaryButton(title: "Start", systemImage: "play.fill") { onPlay() }
        }
        .padding(16)
        .background(RoundedRectangle(cornerRadius: 20, style: .continuous).fill(Color(.secondarySystemGroupedBackground)))
        .task(id: "\(routeCoords.count)-\(Int(routeLength))-\(session.travelMode.rawValue)-\(session.trafficLevel.rawValue)") {
            estimatedSeconds = nil
            let path = RoutePath(routeCoords)
            let mode = session.travelMode
            let base = mode.baseSpeed
            let traffic = session.trafficLevel
            let seconds = await Task.detached(priority: .userInitiated) {
                MotionModel.estimateDuration(of: path, mode: mode, base: base, traffic: traffic)
            }.value
            if !Task.isCancelled { estimatedSeconds = seconds }
        }
    }

    // MARK: Draw / GPX

    private var extrasCard: some View {
        VStack(spacing: 0) {
            extraRow(icon: "pencil.tip", title: "Draw a path on the map", action: onDraw)
            Divider().padding(.leading, 52)
            extraRow(icon: "square.and.arrow.down", title: "Import GPX file", action: onImportGPX)
            if hasRoute {
                Divider().padding(.leading, 52)
                extraRow(icon: "square.and.arrow.up", title: "Share route as GPX", action: onExportGPX)
            }
        }
        .background(RoundedRectangle(cornerRadius: 20, style: .continuous).fill(Color(.secondarySystemGroupedBackground)))
    }

    private func extraRow(icon: String, title: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            HStack(spacing: 14) {
                Image(systemName: icon)
                    .font(.body.weight(.semibold))
                    .foregroundStyle(LocusTheme.accent)
                    .frame(width: 24)
                Text(title)
                    .font(.subheadline.weight(.medium))
                    .foregroundStyle(.primary)
                Spacer()
                Image(systemName: "chevron.right")
                    .font(.caption.weight(.bold))
                    .foregroundStyle(.tertiary)
            }
            .padding(.horizontal, 16)
            .padding(.vertical, 14)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }
}
