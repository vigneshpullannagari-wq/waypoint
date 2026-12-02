import SwiftUI

struct JoystickPad: View {
    /// Direction being auto-walked (shown as a parked knob when your finger is off).
    var held: CGVector = .zero
    var onChange: (CGVector) -> Void

    @State private var dragOffset: CGSize = .zero
    @State private var dragging = false
    private let radius: CGFloat = 52

    private var isHolding: Bool {
        !dragging && hypot(held.dx, held.dy) > 0.08
    }

    private var knobOffset: CGSize {
        if dragging { return dragOffset }
        if isHolding { return CGSize(width: held.dx * radius, height: held.dy * radius) }
        return .zero
    }

    var body: some View {
        ZStack {
            Circle()
                .frame(width: radius * 2 + 28, height: radius * 2 + 28)
                .locusGlass(.clear, in: Circle())

            Circle()
                .stroke(LocusTheme.accent.opacity(0.4), lineWidth: 2)
                .frame(width: radius * 2, height: radius * 2)

            Circle()
                .fill(isHolding ? LocusTheme.accentSecondary : LocusTheme.accent)
                .frame(width: 44, height: 44)
                .overlay {
                    if isHolding {
                        Image(systemName: "figure.walk.motion")
                            .font(.caption.weight(.bold))
                            .foregroundStyle(.black)
                    }
                }
                .shadow(color: (isHolding ? LocusTheme.accentSecondary : LocusTheme.accent).opacity(0.45), radius: 8)
                .offset(knobOffset)
                .gesture(
                    DragGesture(minimumDistance: 0)
                        .onChanged { value in
                            dragging = true
                            let limited = clamp(value.translation, radius: radius)
                            dragOffset = limited
                            onChange(CGVector(dx: limited.width / radius, dy: limited.height / radius))
                        }
                        .onEnded { _ in
                            dragging = false
                            withAnimation(.spring(response: 0.25, dampingFraction: 0.7)) {
                                dragOffset = .zero
                            }
                            onChange(.zero)
                        }
                )
                .animation(.spring(response: 0.25, dampingFraction: 0.7), value: isHolding)
        }
        .accessibilityLabel(isHolding ? "Movement joystick, auto-walking" : "Movement joystick")
    }

    private func clamp(_ translation: CGSize, radius: CGFloat) -> CGSize {
        let length = sqrt(translation.width * translation.width + translation.height * translation.height)
        guard length > radius else { return translation }
        let scale = radius / length
        return CGSize(width: translation.width * scale, height: translation.height * scale)
    }
}
