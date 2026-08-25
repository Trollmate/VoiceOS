import SwiftUI

// ---------------------------------------------------------------------------
// Liquid glass.
//
// A reusable shell rather than a one-off decoration for the loop bubble: every
// property that makes it look like glass is a number on GlassStyle, so the same
// object can be a 30pt indicator, a 200pt hero blob, or a card behind text
// without any of it being rebuilt.
//
// It is built out of the four things light actually does when it meets a thick
// drop of glass, stacked in that order:
//
//   1. Transmission - the body is genuinely translucent, so what is behind it
//                     shows through softened rather than being faked with grey.
//   2. Dispersion   - the rim splits light into colour, because the surface
//                     turns fastest there. This is the rainbow, and it is the
//                     single detail that separates "glass" from "a grey circle".
//   3. Reflection   - one light source, up and to the left: a soft crescent
//                     where the surface faces it, and a hairline where the
//                     surface turns away fastest.
//   4. Absorption   - the rim darkens, because at a grazing angle light is
//                     reflected back inside instead of passing through.
//
// The outline breathes. That is deliberate and it is the whole difference
// between glass and liquid glass: a perfectly circular lens reads as a lens,
// one whose edge moves reads as a drop that has not finished settling.
//
// Note on the implementation: the physically correct version of this is a
// Metal fragment shader that samples and bends what is behind it per colour
// channel, and that shader exists at App/Shaders/LiquidGlass.metal. Compiling
// it needs the Metal toolchain, which ships with Xcode and not with the
// Command Line Tools. This file is the toolchain-free build of the same look —
// everything except true refraction of the content behind the glass.
// ---------------------------------------------------------------------------

/// Every knob the look has. Defaults are tuned for a small indicator; scale
/// `dispersion` and `specular` down as the shape gets bigger, since both are
/// rim effects and a large rim is a lot more pixels.
struct GlassStyle {
    /// Colour of the body and of the glow behind it.
    var tint: Color = .orange
    /// Strength of the prismatic fringe around the rim. The rainbow.
    var dispersion: Double = 0.55
    /// How much colour the body itself holds. 0 is water, 1 is stained glass.
    var density: Double = 0.5
    /// Strength of the highlight crescent and the bright edge.
    var specular: Double = 0.9
    /// How far the outline wanders from a circle, as a fraction of the radius.
    var wobble: Double = 0.045
    /// Strength of the bloom sitting behind the glass.
    var glow: Double = 0.8
    /// Degrees per second the dispersion band travels around the rim.
    var spin: Double = 14
    /// Degrees per second the highlight travels around the rim.
    ///
    /// A real reflection does not move, because the light it is reflecting does
    /// not move — so this is a lie. It is kept because a bright arc pinned to
    /// one spot on a rim that is otherwise turning reads as a stuck artefact
    /// rather than as a highlight. Turning it slowly, and against the spectrum,
    /// makes the whole rim feel like one moving surface.
    var sheenSpin: Double = -20

    static let indicator = GlassStyle()
}

/// A circle whose radius breathes. Two harmonics at different speeds, so the
/// outline never visibly repeats.
struct LiquidBlob: Shape {
    var wobble: Double
    var phase: Double

    func path(in rect: CGRect) -> Path {
        // Everything here stays in Double: mixing Double angles with CGFloat
        // geometry makes the trig calls ambiguous on 64-bit, where the two
        // types are distinct.
        let centreX = Double(rect.midX)
        let centreY = Double(rect.midY)
        let base = Double(min(rect.width, rect.height)) / 2
        let steps = 96

        var path = Path()
        for step in 0...steps {
            let angle = Double(step) / Double(steps) * 2 * .pi
            let wander = wobble * (sin(angle * 3 + phase * 0.85) * 0.60 +
                                   sin(angle * 5 - phase * 0.55) * 0.40)
            let radius = base * (1 + wander)
            let point = CGPoint(x: centreX + cos(angle) * radius,
                                y: centreY + sin(angle) * radius)
            step == 0 ? path.move(to: point) : path.addLine(to: point)
        }
        path.closeSubpath()
        return path
    }
}

/// The glass object itself. Anything passed as `content` sits inside the glass
/// and is tinted and shadowed by it; the glow and the rim are drawn around it.
struct LiquidGlassOrb<Content: View>: View {
    var size: CGFloat
    var style: GlassStyle = .indicator
    @ViewBuilder var content: () -> Content

    init(size: CGFloat,
         style: GlassStyle = .indicator,
         @ViewBuilder content: @escaping () -> Content = { EmptyView() }) {
        self.size = size
        self.style = style
        self.content = content
    }

    var body: some View {
        TimelineView(.animation) { timeline in
            let time = timeline.date.timeIntervalSinceReferenceDate
            let shape = LiquidBlob(wobble: style.wobble, phase: time)

            ZStack {
                glow(shape)
                body(shape)
                interior(shape)
                content()
                absorption(shape)
                dispersion(shape, time: time)
                reflection(shape, time: time)
            }
            .frame(width: size, height: size)
        }
    }

    /// The bloom behind the glass. Drawn from the same shape so the light
    /// leaving the object has the object's outline rather than being a
    /// generic circular halo behind it.
    private func glow(_ shape: LiquidBlob) -> some View {
        ZStack {
            shape.fill(style.tint)
                .blur(radius: size * 0.40)
                .scaleEffect(1.30)
                .opacity(0.85 * style.glow)

            shape.fill(style.tint)
                .blur(radius: size * 0.16)
                .scaleEffect(1.08)
                .opacity(0.55 * style.glow)
        }
        .allowsHitTesting(false)
    }

    /// Real translucency. Over a transparent panel the material samples the
    /// desktop, so the glass actually carries what is behind the window rather
    /// than a painted approximation of it.
    private func body(_ shape: LiquidBlob) -> some View {
        ZStack {
            shape.fill(.ultraThinMaterial)
            shape.fill(Color(red: 0.05, green: 0.05, blue: 0.07).opacity(0.42))
        }
    }

    /// The colour held in the body, brightest low and centre where the glass is
    /// thickest, falling to nothing before it reaches the rim.
    private func interior(_ shape: LiquidBlob) -> some View {
        shape
            .fill(RadialGradient(
                stops: [
                    .init(color: style.tint.opacity(0.80 * style.density), location: 0.00),
                    .init(color: style.tint.opacity(0.26 * style.density), location: 0.42),
                    .init(color: .clear,                                   location: 0.88),
                ],
                center: UnitPoint(x: 0.5, y: 0.58),
                startRadius: 0,
                endRadius: size * 0.62))
            .blur(radius: size * 0.05)
    }

    /// The rim goes dark because light meeting it at a grazing angle is turned
    /// back inside instead of coming through.
    private func absorption(_ shape: LiquidBlob) -> some View {
        shape
            .fill(RadialGradient(
                stops: [
                    .init(color: .clear,               location: 0.52),
                    .init(color: .black.opacity(0.28), location: 0.86),
                    .init(color: .black.opacity(0.60), location: 1.00),
                ],
                center: .center,
                startRadius: 0,
                endRadius: size * 0.5))
    }

    /// The rainbow. Two strokes of the same spectrum at different widths and
    /// blurs — a wide soft one for the bloom of colour, a tight one for the
    /// fringe itself — added rather than blended so it reads as light.
    private func dispersion(_ shape: LiquidBlob, time: Double) -> some View {
        let spectrum = AngularGradient(
            gradient: Gradient(colors: [
                Color(red: 1.00, green: 0.24, blue: 0.36),
                Color(red: 1.00, green: 0.72, blue: 0.20),
                Color(red: 0.52, green: 1.00, blue: 0.44),
                Color(red: 0.24, green: 0.86, blue: 1.00),
                Color(red: 0.46, green: 0.36, blue: 1.00),
                Color(red: 1.00, green: 0.24, blue: 0.36),
            ]),
            center: .center,
            angle: .degrees(time * style.spin))

        return ZStack {
            shape.stroke(spectrum, lineWidth: size * 0.150)
                .blur(radius: size * 0.090)
                .opacity(0.95)

            shape.stroke(spectrum, lineWidth: size * 0.055)
                .blur(radius: size * 0.020)
        }
        .blendMode(.plusLighter)
        .opacity(style.dispersion)
        .allowsHitTesting(false)
    }

    /// One light, up and to the left: a soft crescent along the arc facing it,
    /// and a hairline on the whole rim where the surface turns away fastest.
    private func reflection(_ shape: LiquidBlob, time: Double) -> some View {
        ZStack {
            shape
                .trim(from: 0.52, to: 0.80)
                .stroke(
                    LinearGradient(
                        colors: [.white.opacity(0), .white.opacity(0.95), .white.opacity(0)],
                        startPoint: .leading, endPoint: .trailing),
                    style: StrokeStyle(lineWidth: size * 0.055, lineCap: .round))
                .blur(radius: size * 0.025)
                .rotationEffect(.degrees(time * style.sheenSpin))

            shape.stroke(.white.opacity(0.45), lineWidth: max(0.5, size * 0.018))
                .blur(radius: size * 0.008)
        }
        .blendMode(.plusLighter)
        .opacity(style.specular)
        .allowsHitTesting(false)
    }
}
