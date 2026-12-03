import SwiftUI

// MARK: - Place look (icon + colour from the name)

enum PlaceStyle {
    private static let rules: [(keywords: [String], icon: String, tint: Color)] = [
        (["home", "house", "ghar", "flat", "apartment"], "house.fill", Color(red: 0.30, green: 0.72, blue: 0.66)),
        (["college", "school", "university", "uni", "class", "campus", "tuition"], "graduationcap.fill", Color(red: 0.42, green: 0.46, blue: 0.95)),
        (["work", "office", "job"], "briefcase.fill", Color(red: 0.62, green: 0.47, blue: 0.35)),
        (["gym", "fitness", "sport", "court", "ground", "stadium"], "dumbbell.fill", Color(red: 0.98, green: 0.55, blue: 0.24)),
        (["cafe", "coffee", "food", "restaurant", "eat", "dinner", "lunch", "biryani"], "fork.knife", Color(red: 0.93, green: 0.36, blue: 0.40)),
        (["friend", "'s", "’s", "bro", "aunt", "uncle", "grandma", "nani", "dadi"], "person.fill", Color(red: 0.90, green: 0.40, blue: 0.70)),
        (["park", "garden", "lake", "beach", "hill"], "leaf.fill", Color(red: 0.35, green: 0.75, blue: 0.40)),
        (["mall", "shop", "market", "store"], "bag.fill", Color(red: 0.66, green: 0.44, blue: 0.92)),
        (["airport", "station", "metro", "bus"], "tram.fill", Color(red: 0.36, green: 0.62, blue: 0.92)),
        (["hospital", "clinic", "doctor"], "cross.case.fill", Color(red: 0.92, green: 0.32, blue: 0.36)),
    ]

    static func icon(for name: String) -> String {
        match(name)?.icon ?? "mappin"
    }

    static func tint(for name: String) -> Color {
        match(name)?.tint ?? LocusTheme.accentSecondary
    }

    private static func match(_ name: String) -> (keywords: [String], icon: String, tint: Color)? {
        let lower = name.lowercased()
        guard !lower.isEmpty else { return nil }
        return rules.first { rule in rule.keywords.contains { lower.contains($0) } }
    }
}

struct PlaceIcon: View {
    var name: String
    var size: CGFloat = 40

    var body: some View {
        let tint = PlaceStyle.tint(for: name)
        Image(systemName: PlaceStyle.icon(for: name))
            .font(.system(size: size * 0.42, weight: .bold))
            .foregroundStyle(.white)
            .frame(width: size, height: size)
            .background(Circle().fill(tint.gradient))
            .accessibilityHidden(true)
    }
}

/// Saved place as a tappable chip on the home card.
struct PlaceChip: View {
    var place: SavedPlace
    var action: () -> Void

    var body: some View {
        Button(action: action) {
            HStack(spacing: 8) {
                PlaceIcon(name: place.name, size: 30)
                Text(place.name)
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(.primary)
                    .lineLimit(1)
            }
            .padding(.leading, 5)
            .padding(.trailing, 14)
            .frame(height: 40)
            .background(Capsule().fill(Color.primary.opacity(0.07)))
            .contentShape(Capsule())
        }
        .buttonStyle(.plain)
        .accessibilityLabel("Teleport to \(place.name)")
    }
}

// MARK: - Markers

/// Pulsing marker for the spoofed position.
struct SpoofDot: View {
    var active: Bool
    var locked: Bool = false
    @State private var pulse = false

    var body: some View {
        let color = locked ? LocusTheme.accentSecondary : LocusTheme.accent
        ZStack {
            Circle()
                .fill(color.opacity(0.25))
                .frame(width: 46, height: 46)
                .scaleEffect(pulse ? 1.15 : 0.85)
                .opacity(active ? 1 : 0.4)
            Circle()
                .fill(color)
                .frame(width: 18, height: 18)
                .overlay(Circle().stroke(.white, lineWidth: 2.5))
                .overlay {
                    if locked {
                        Image(systemName: "lock.fill")
                            .font(.system(size: 8, weight: .bold))
                            .foregroundStyle(.white)
                    }
                }
                .shadow(color: .black.opacity(0.3), radius: 3, y: 1)
        }
        .onAppear {
            withAnimation(.easeInOut(duration: 1.2).repeatForever(autoreverses: true)) {
                pulse = true
            }
        }
        .accessibilityLabel(locked ? "Locked spoofed location" : "Spoofed location")
    }
}

// MARK: - Buttons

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
                .frame(height: 52)
                .background(Capsule().fill(LocusTheme.accent.opacity(isEnabled ? 1 : 0.45)))
                .contentShape(Capsule())
        }
        .buttonStyle(.plain)
    }
}

/// Quiet full-width button (home card: Places / Route).
struct GhostButton: View {
    var title: String
    var systemImage: String
    var action: () -> Void

    var body: some View {
        Button(action: action) {
            Label(title, systemImage: systemImage)
                .font(.subheadline.weight(.semibold))
                .foregroundStyle(.primary)
                .frame(maxWidth: .infinity)
                .frame(height: 44)
                .background(Capsule().fill(Color.primary.opacity(0.07)))
                .contentShape(Capsule())
        }
        .buttonStyle(.plain)
    }
}

struct CircleButton: View {
    var systemName: String
    var tint: Color? = nil
    var label: String
    var action: () -> Void
    @Environment(\.isEnabled) var isEnabled

    var body: some View {
        Button(action: action) {
            Image(systemName: systemName)
                .font(.subheadline.weight(.bold))
                .foregroundStyle(tint ?? Color.primary)
                .frame(width: 38, height: 38)
                .background(Circle().fill((tint ?? Color.primary).opacity(tint == nil ? 0.08 : 0.16)))
                .contentShape(Circle())
                .opacity(isEnabled ? 1 : 0.4)
        }
        .buttonStyle(.plain)
        .accessibilityLabel(label)
    }
}

/// Walk there / Drive there.
struct TravelButton: View {
    var mode: TravelMode
    var speedKmh: Double
    var isLoading: Bool
    var action: () -> Void
    @Environment(\.isEnabled) var isEnabled

    var body: some View {
        Button(action: action) {
            HStack(spacing: 10) {
                Group {
                    if isLoading {
                        ProgressView()
                    } else {
                        Image(systemName: mode.icon)
                            .font(.body.weight(.semibold))
                    }
                }
                .frame(width: 22)
                VStack(alignment: .leading, spacing: 0) {
                    Text(mode == .walk ? "Walk there" : "Drive there")
                        .font(.subheadline.weight(.semibold))
                    Text(String(format: mode == .drive ? "~%.0f km/h in traffic" : "~%.0f km/h", speedKmh))
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .monospacedDigit()
                }
                Spacer(minLength: 0)
            }
            .foregroundStyle(Color.primary)
            .padding(.horizontal, 14)
            .frame(maxWidth: .infinity)
            .frame(height: 52)
            .background(RoundedRectangle(cornerRadius: 16, style: .continuous).fill(Color.primary.opacity(0.07)))
            .contentShape(RoundedRectangle(cornerRadius: 16, style: .continuous))
            .opacity(isEnabled || isLoading ? 1 : 0.5)
        }
        .buttonStyle(.plain)
    }
}

/// Small action used in the live card when a new pin is dropped.
struct CompactAction: View {
    var title: String
    var systemImage: String
    var prominent: Bool = false
    var isLoading: Bool = false
    var action: () -> Void
    @Environment(\.isEnabled) var isEnabled

    var body: some View {
        Button(action: action) {
            HStack(spacing: 6) {
                if isLoading {
                    ProgressView()
                } else {
                    Image(systemName: systemImage)
                }
                Text(title)
            }
            .font(.subheadline.weight(.semibold))
            .foregroundStyle(prominent ? Color.black : Color.primary)
            .frame(maxWidth: .infinity)
            .frame(height: 44)
            .background(Capsule().fill(prominent ? LocusTheme.accent : Color.primary.opacity(0.07)))
            .contentShape(Capsule())
            .opacity(isEnabled || isLoading ? 1 : 0.5)
        }
        .buttonStyle(.plain)
    }
}

// MARK: - Rows & banners

struct ResultRow: View {
    var icon: String
    var tint: Color
    var title: String
    var subtitle: String?
    var action: () -> Void

    var body: some View {
        Button(action: action) {
            HStack(spacing: 12) {
                Image(systemName: icon)
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(tint)
                    .frame(width: 30, height: 30)
                    .background(Circle().fill(tint.opacity(0.14)))
                VStack(alignment: .leading, spacing: 1) {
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
            .padding(.vertical, 8)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }
}

struct InfoBanner: View {
    var icon: String
    var tint: Color
    var text: String

    var body: some View {
        HStack(spacing: 8) {
            Image(systemName: icon)
                .foregroundStyle(tint)
            Text(text)
                .font(.subheadline.weight(.semibold))
                .foregroundStyle(.primary)
                .fixedSize(horizontal: false, vertical: true)
            Spacer(minLength: 0)
        }
        .padding(12)
        .background(RoundedRectangle(cornerRadius: 14, style: .continuous).fill(tint.opacity(0.14)))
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
                .frame(width: 22, height: 22)
                .background(Circle().fill(LocusTheme.accent))
            Text(text)
                .font(.subheadline)
                .fixedSize(horizontal: false, vertical: true)
        }
    }
}

// MARK: - Home card bits

struct SectionLabel: View {
    var title: String
    var actionTitle: String?
    var action: () -> Void

    var body: some View {
        HStack {
            Text(title.uppercased())
                .font(.caption.weight(.bold))
                .foregroundStyle(.secondary)
                .tracking(0.5)
            Spacer()
            if let actionTitle {
                Button(actionTitle, action: action)
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(LocusTheme.accent)
                    .buttonStyle(.plain)
            }
        }
    }
}

// MARK: - Tab bar

struct BarTabLabel: View {
    var title: String
    var systemName: String
    var active: Bool = false

    var body: some View {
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
}

struct BarTab: View {
    var title: String
    var systemName: String
    var active: Bool = false
    var action: () -> Void

    var body: some View {
        Button(action: action) {
            BarTabLabel(title: title, systemName: systemName, active: active)
        }
        .buttonStyle(.plain)
    }
}

enum SpeedPreset: Double, CaseIterable, Identifiable {
    case slow = 0.5
    case normal = 1.0
    case fast = 1.5
    case faster = 2.0
    case fastest = 3.0

    var id: Double { rawValue }
    var factor: Double { rawValue }

    var title: String {
        switch self {
        case .slow: return "Slow (½×)"
        case .normal: return "Normal (1×)"
        case .fast: return "Fast (1.5×)"
        case .faster: return "Faster (2×)"
        case .fastest: return "Fastest (3×)"
        }
    }
}

struct InfoPill: View {
    var icon: String
    var text: String

    var body: some View {
        HStack(spacing: 5) {
            Image(systemName: icon)
                .font(.caption2.weight(.bold))
            Text(text)
                .font(.caption.weight(.semibold))
                .monospacedDigit()
                .lineLimit(1)
        }
        .foregroundStyle(.secondary)
        .padding(.horizontal, 10)
        .frame(height: 28)
        .background(Capsule().fill(Color.primary.opacity(0.07)))
    }
}
