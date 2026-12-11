import SwiftUI

/// A glint on a completed card's border, like light on a metal rim. It stays
/// still, at the top-left, where the light "is".
struct SheenBorder: View {
    let cornerRadius: CGFloat
    let lineWidth: CGFloat

    var body: some View {
        RoundedRectangle(cornerRadius: cornerRadius)
            .strokeBorder(
                AngularGradient(
                    gradient: Gradient(stops: [
                        .init(color: .white.opacity(0), location: 0.00),
                        .init(color: .white.opacity(0.85), location: 0.06),
                        .init(color: .white.opacity(0), location: 0.14),
                        .init(color: .white.opacity(0), location: 0.46),
                        .init(color: .white.opacity(0.35), location: 0.53),
                        .init(color: .white.opacity(0), location: 0.60),
                        .init(color: .white.opacity(0), location: 1.00),
                    ]),
                    center: .center,
                    angle: .degrees(-135)
                ),
                lineWidth: lineWidth
            )
            .allowsHitTesting(false)
            .accessibilityHidden(true)
    }
}
