import SwiftUI

/// Pick how busy the roads are. Changes the whole feel of a trip
/// (signals, jams, slow stretches, pace), not just top speed.
struct TrafficSheet: View {
    @EnvironmentObject private var session: SpoofSession
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        VStack(alignment: .leading, spacing: 18) {
            HStack(alignment: .firstTextBaseline) {
                VStack(alignment: .leading, spacing: 4) {
                    Text("Traffic")
                        .font(.title2.weight(.bold))
                    Text("How busy the roads are on your trips.")
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                }
                Spacer()
                Button("Done") { dismiss() }
                    .font(.body.weight(.semibold))
            }

            VStack(spacing: 10) {
                ForEach(TrafficLevel.allCases) { level in
                    TrafficOption(
                        level: level,
                        selected: session.trafficLevel == level,
                        driveKmh: averageKmh(.drive, level),
                        walkKmh: averageKmh(.walk, level)
                    ) {
                        UISelectionFeedbackGenerator().selectionChanged()
                        session.trafficLevel = level
                    }
                }
            }

            if session.routeActive {
                Label("Applies to your current trip from the next stretch of road.", systemImage: "info.circle")
                    .font(.footnote)
                    .foregroundStyle(.secondary)
            }
        }
        .padding(20)
    }

    private func averageKmh(_ mode: TravelMode, _ level: TrafficLevel) -> Int {
        Int((mode.baseSpeed * MotionModel.averageFraction(for: mode, traffic: level) * 3.6).rounded())
    }
}

private struct TrafficOption: View {
    var level: TrafficLevel
    var selected: Bool
    var driveKmh: Int
    var walkKmh: Int
    var action: () -> Void

    private var tint: Color {
        switch level {
        case .empty: return LocusTheme.accent
        case .light: return LocusTheme.statusGood
        case .normal: return LocusTheme.statusWarn
        case .heavy: return LocusTheme.statusBad
        }
    }

    var body: some View {
        Button(action: action) {
            HStack(spacing: 14) {
                Image(systemName: level.icon)
                    .font(.body.weight(.semibold))
                    .foregroundStyle(tint)
                    .frame(width: 44, height: 44)
                    .background(Circle().fill(tint.opacity(0.15)))

                VStack(alignment: .leading, spacing: 2) {
                    Text(level.title)
                        .font(.body.weight(.semibold))
                        .foregroundStyle(.primary)
                    Text(level.detail)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                }

                Spacer(minLength: 8)

                VStack(alignment: .trailing, spacing: 2) {
                    Text("~\(driveKmh) km/h")
                        .font(.subheadline.weight(.semibold).monospacedDigit())
                        .foregroundStyle(.primary)
                    Text("walk \(walkKmh)")
                        .font(.caption2.monospacedDigit())
                        .foregroundStyle(.secondary)
                }
            }
            .padding(12)
            .background(
                RoundedRectangle(cornerRadius: 18, style: .continuous)
                    .fill(selected ? tint.opacity(0.12) : Color.primary.opacity(0.05))
            )
            .overlay(
                RoundedRectangle(cornerRadius: 18, style: .continuous)
                    .stroke(selected ? tint : Color.clear, lineWidth: 2)
            )
            .contentShape(RoundedRectangle(cornerRadius: 18, style: .continuous))
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(selected ? .isSelected : [])
    }
}
