import SwiftUI

extension View {
    /// A frosted card surface. We deliberately fake the glass with layered
    /// translucent fills + a hairline top-lit stroke instead of a real
    /// backdrop material: backdrop blur needs a live compositor (it renders
    /// opaque in offscreen snapshots and is unreliable inside a menu-bar
    /// popover), whereas this reads identically everywhere and stays crisp.
    func glassCard(cornerRadius: CGFloat = Design.cardRadius, tint: Color? = nil) -> some View {
        modifier(GlassCard(cornerRadius: cornerRadius, tint: tint))
    }
}

/// The frosted card: layered translucent fills, a top-lit sheen, a quiet
/// gradient edge (accented only when the card carries a warning) and a soft
/// drop shadow so it floats on the backdrop. Reduce Transparency swaps the
/// see-through fills for a solid surface.
private struct GlassCard: ViewModifier {
    let cornerRadius: CGFloat
    let tint: Color?
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency

    func body(content: Content) -> some View {
        let shape = RoundedRectangle(cornerRadius: cornerRadius)
        content
            .padding(Design.l)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background {
                ZStack {
                    shape.fill(reduceTransparency ? Palette.dusk : .white.opacity(0.055))  // frost
                    if let tint { shape.fill(tint.opacity(0.07)) }   // status wash: a hint, not a flood
                    shape.fill(
                        LinearGradient(                              // top-lit sheen
                            colors: [.white.opacity(0.07), .clear],
                            startPoint: .top, endPoint: .center
                        )
                    )
                }
                .shadow(color: .black.opacity(0.30), radius: 10, y: 5)
            }
            .gradientEdge(cornerRadius: cornerRadius, accent: tint)
    }
}

/// A compact ring gauge for the menu bar: a colored arc that fills with
/// usage so it reads unmistakably as a consumption meter, not a weather
/// glyph.
struct UsageRing: View {
    var value: Double // 0...100
    var diameter: CGFloat = 13
    var lineWidth: CGFloat = 2.6
    var tint: Color? = nil   // overrides the usage ramp (e.g. a warning color)

    var body: some View {
        ZStack {
            Circle().stroke(.secondary.opacity(0.35), lineWidth: lineWidth)
            Circle()
                .trim(from: 0, to: min(max(value, 0), 100) / 100)
                .stroke(
                    tint ?? Color.usageStatus(value),
                    style: StrokeStyle(lineWidth: lineWidth, lineCap: .round)
                )
                .rotationEffect(.degrees(-90))
                .animation(.snappy(duration: 0.4), value: value)
        }
        .frame(width: diameter, height: diameter)
    }
}
