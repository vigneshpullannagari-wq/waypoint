import CoreLocation
import SwiftUI

struct RoutePlannerSheet: View {
    @Binding var start: CLLocationCoordinate2D?
    @Binding var end: CLLocationCoordinate2D?
    @Binding var isRouting: Bool
    @Binding var loop: Bool
    var routeCoords: [CLLocationCoordinate2D]
    var onBuild: () -> Void
    var onPlay: () -> Void
    var onImportGPX: () -> Void
    var onExportGPX: () -> Void
    var onDraw: () -> Void
    var onClear: () -> Void

    @EnvironmentObject var session: SpoofSession
    @Environment(\.dismiss) var dismiss

    private var routeLength: CLLocationDistance {
        SpoofSession.length(of: routeCoords)
    }

    private var metersPerSecond: Double {
        max(0.1, session.travelMode.baseSpeed * session.speedFactor)
    }

    var body: some View {
        NavigationStack {
            List {
                Section {
                    Picker("Travel mode", selection: $session.travelMode) {
                        ForEach(TravelMode.allCases) { mode in
                            Label(mode.title, systemImage: mode.icon).tag(mode)
                        }
                    }
                    .pickerStyle(.segmented)
                    .listRowBackground(Color.clear)
                    .listRowInsets(EdgeInsets(top: 4, leading: 0, bottom: 4, trailing: 0))

                    VStack(alignment: .leading, spacing: 6) {
                        HStack {
                            Text("Speed")
                            Spacer()
                            Text(String(format: "%.0f km/h", session.currentSpeedKmh))
                                .monospacedDigit()
                                .foregroundStyle(.secondary)
                        }
                        Slider(value: $session.speedFactor, in: 0.5...3, step: 0.25)
                            .tint(LocusTheme.accent)
                    }
                } header: {
                    Text("How you move")
                } footer: {
                    Text("Also used by the joystick. Speed varies a little on its own so movement looks natural.")
                }

                Section("Road route") {
                    pointRow(
                        title: "From",
                        value: start.map(Format.coordinate) ?? "Where you are now",
                        isSet: start != nil,
                        setLabel: "Use pin",
                        canSet: session.pin != nil,
                        onSet: { start = session.pin },
                        onReset: { start = nil }
                    )
                    pointRow(
                        title: "To",
                        value: (end ?? session.pin).map(Format.coordinate) ?? "Drop a pin on the map",
                        isSet: end != nil,
                        setLabel: "Use pin",
                        canSet: session.pin != nil,
                        onSet: { end = session.pin },
                        onReset: { end = nil }
                    )
                    Button {
                        onBuild()
                    } label: {
                        HStack {
                            Label("Find route on roads", systemImage: "road.lanes")
                            Spacer()
                            if isRouting { ProgressView() }
                        }
                    }
                    .disabled(isRouting)
                }

                if routeCoords.count > 1 {
                    Section("Your route") {
                        LabeledContent("Distance", value: Format.distance(routeLength))
                        LabeledContent("Time at this speed", value: Format.duration(routeLength / metersPerSecond))
                        Toggle("Repeat (go back and forth)", isOn: $loop)
                            .tint(LocusTheme.accent)
                        Button {
                            onPlay()
                        } label: {
                            Label("Start route", systemImage: "play.fill")
                                .font(.body.weight(.semibold))
                        }
                        Button(action: onExportGPX) {
                            Label("Share as GPX", systemImage: "square.and.arrow.up")
                        }
                        Button(role: .destructive, action: onClear) {
                            Label("Clear route", systemImage: "trash")
                        }
                    }
                }

                Section {
                    Button(action: onDraw) {
                        Label("Draw a path on the map", systemImage: "pencil.tip")
                    }
                    Button(action: onImportGPX) {
                        Label("Import GPX file", systemImage: "square.and.arrow.down")
                    }
                } header: {
                    Text("Other ways")
                } footer: {
                    Text("Roads come from Apple Maps. Cycling uses driving roads because Apple Maps has no cycling directions.")
                }
            }
            .navigationTitle("Routes")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("Done") { dismiss() }
                }
            }
        }
    }

    private func pointRow(
        title: String,
        value: String,
        isSet: Bool,
        setLabel: String,
        canSet: Bool,
        onSet: @escaping () -> Void,
        onReset: @escaping () -> Void
    ) -> some View {
        HStack {
            VStack(alignment: .leading, spacing: 2) {
                Text(title)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                Text(value)
                    .font(.subheadline.monospacedDigit())
                    .lineLimit(1)
            }
            Spacer()
            if isSet {
                Button("Reset", action: onReset)
                    .buttonStyle(.borderless)
            } else {
                Button(setLabel, action: onSet)
                    .buttonStyle(.borderless)
                    .disabled(!canSet)
            }
        }
    }
}
