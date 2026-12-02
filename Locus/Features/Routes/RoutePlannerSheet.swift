import CoreLocation
import SwiftUI

/// From → To, Walk or Drive, Start. Extras (draw, GPX, repeat) tucked below.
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

    private var hasRoute: Bool { routeCoords.count > 1 }

    private var routeLength: CLLocationDistance {
        SpoofSession.length(of: routeCoords)
    }

    private var metersPerSecond: Double {
        max(0.1, session.travelMode.baseSpeed * session.speedFactor)
    }

    private var fromText: String {
        if let start { return Format.coordinate(start) }
        return session.isSpoofing ? "Where you are now (spoofed)" : "Your real location"
    }

    private var toText: String {
        if let end { return Format.coordinate(end) }
        if let pin = session.pin { return "Dropped pin · \(Format.coordinate(pin))" }
        return "Drop a pin on the map first"
    }

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(spacing: 16) {
                    endpointsCard
                    modePicker
                    if hasRoute {
                        summaryCard
                    } else {
                        PrimaryButton(title: isRouting ? "Finding a route…" : "Find route", systemImage: "arrow.triangle.turn.up.right.diamond.fill") {
                            onBuild()
                        }
                        .disabled(isRouting || (end == nil && session.pin == nil))
                    }
                    extrasCard
                }
                .padding(.horizontal, 16)
                .padding(.top, 8)
                .padding(.bottom, 24)
            }
            .background(Color(.systemGroupedBackground))
            .navigationTitle("Route")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("Done") { dismiss() }
                }
            }
        }
    }

    // From / To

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
                endpointRow(label: "From", value: fromText, actionTitle: fromActionTitle) {
                    if start == nil { start = session.pin } else { start = nil }
                }
                Divider().padding(.vertical, 10)
                endpointRow(label: "To", value: toText, actionTitle: end == nil ? nil : "Reset") {
                    end = nil
                }
            }
        }
        .padding(16)
        .background(RoundedRectangle(cornerRadius: 20, style: .continuous).fill(Color(.secondarySystemGroupedBackground)))
    }

    private var fromActionTitle: String? {
        if start != nil { return "Reset" }
        return session.pin != nil ? "Use pin" : nil
    }

    private func endpointRow(label: String, value: String, actionTitle: String?, onAction: @escaping () -> Void) -> some View {
        HStack {
            VStack(alignment: .leading, spacing: 2) {
                Text(label)
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(.secondary)
                Text(value)
                    .font(.subheadline.weight(.medium))
                    .lineLimit(1)
            }
            Spacer(minLength: 8)
            if let actionTitle {
                Button(actionTitle, action: onAction)
                    .font(.subheadline.weight(.semibold))
                    .buttonStyle(.borderless)
            }
        }
    }

    // Walk / Drive

    private var modePicker: some View {
        HStack(spacing: 10) {
            ForEach(TravelMode.allCases) { mode in
                let selected = session.travelMode == mode
                Button {
                    session.travelMode = mode
                    UISelectionFeedbackGenerator().selectionChanged()
                } label: {
                    VStack(spacing: 4) {
                        Image(systemName: mode.icon)
                            .font(.title3.weight(.semibold))
                        Text(mode.title)
                            .font(.subheadline.weight(.semibold))
                        Text(String(format: "%.0f km/h", mode.baseSpeed * session.speedFactor * 3.6))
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

    // Route found

    private var summaryCard: some View {
        VStack(spacing: 14) {
            HStack(alignment: .firstTextBaseline) {
                Text(Format.duration(routeLength / metersPerSecond))
                    .font(.title.weight(.bold))
                Text(Format.distance(routeLength))
                    .font(.headline)
                    .foregroundStyle(.secondary)
                Spacer()
                Button(role: .destructive, action: onClear) {
                    Image(systemName: "xmark.circle.fill")
                        .font(.title2)
                        .foregroundStyle(.secondary)
                }
                .buttonStyle(.plain)
                .accessibilityLabel("Clear route")
            }

            Toggle(isOn: $loop) {
                Label("Repeat back and forth", systemImage: "repeat")
                    .font(.subheadline)
            }
            .tint(LocusTheme.accent)

            PrimaryButton(title: "Start", systemImage: "play.fill") { onPlay() }
        }
        .padding(16)
        .background(RoundedRectangle(cornerRadius: 20, style: .continuous).fill(Color(.secondarySystemGroupedBackground)))
    }

    // Draw / GPX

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
