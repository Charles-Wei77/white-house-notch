import SwiftUI

/// A number whose changed digits roll: the next one comes from above as it grows, from below as it
/// falls. SwiftUI has this as `.contentTransition(.numericText)`, which draws every digit at a new
/// size on every frame, and CoreGraphics keeps them all: a few presses of a volume key left 100 MB
/// behind until the next start (2026-12-25). Here each character is a text of its own and only moves.
struct RollingNumber: View {
    let text: String
    /// Tells which way it rolls; without one, as a number that grows.
    var value: Double?

    init(_ text: String, value: Double? = nil) {
        self.text = text
        self.value = value
    }

    /// Kept by reference: a digit on its way out was drawn before the change that sends it out.
    private final class Way {
        var value: Double?
        var isDown = false
    }
    @State private var way = Way()

    var body: some View {
        if way.value != value {
            way.isDown = (value ?? 0) < (way.value ?? 0)
            way.value = value
        }
        return HStack(spacing: 0) {
            // By its place from the end: 9% to 10% turns the 9 and leaves the % alone.
            ForEach(Array(text.reversed().enumerated().reversed()), id: \.offset) { _, character in
                ZStack {
                    Text(String(character))
                        .id(character)
                        .transition(Roll(way: way))
                }
            }
        }
        // Short of room each digit would be cut on its own.
        .fixedSize()
        .accessibilityRepresentation { Text(text) }
    }

    private struct Roll: Transition {
        let way: Way

        func body(content: Content, phase: TransitionPhase) -> some View {
            let share = phase.value * (way.isDown ? -0.4 : 0.4)
            content
                .visualEffect { view, box in view.offset(y: box.size.height * share) }
                .blur(radius: phase.isIdentity ? 0 : 2)
                .opacity(phase.isIdentity ? 1 : 0)
        }
    }
}
