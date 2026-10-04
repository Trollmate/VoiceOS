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
    /// How much of the bloom behind the object is the turning spectrum rather
    /// than the flat tint. 0 leaves the glow exactly as it was.
    var rainbowGlow: Double = 0
    /// Seconds for that bloom to make one turn.
    var rainbowGlowSecondsPerTurn: Double = 4
    /// Extra spread on the spectrum bloom, as a multiple of the original blur.
    /// Below 1 keeps the hues distinct; above 1 softens them together.
    var rainbowGlowSpread: Double = 1
    /// Strength of the outer glow bleeding back in across the rim: brightest at
    /// the edge, fading toward the middle. Distinct from `rainbowInterior`,
    /// which lights the object from its centre outward.
    var rimInnerGlow: Double = 0
    /// How far in that bleed reaches. 0 hugs the rim, 1 reaches the centre.
    var rimInnerGlowReach: Double = 0.5
    /// How much of the glow *inside* the body is the turning spectrum rather
    /// than the flat tint. 0 leaves the interior exactly as it was.
    var rainbowInterior: Double = 0
    /// Strength of a rainbow band around the outside. 0 leaves the object
    /// exactly as it was before any of this existed.
    var rainbowRing: Double = 0
    /// Seconds for that band to make one turn.
    var rainbowSecondsPerTurn: Double = 4
    /// Draws the rim fringe in white instead of the spectrum. Same thickness
    /// and brightness, no colour — the rainbow then lives only behind the glass.
    var rimWhite: Bool = false
    /// Wraps the rim fringe's angle so it renders as an actual spectrum.
    ///
    /// `time` is seconds since 2001 (~7.8e8), so `time * spin` is an angle of
    /// ~1e10 degrees — no fractional precision survives and the conic sweep
    /// collapses to one flat colour. The rim has therefore never been prismatic,
    /// only pink. Off by default so the original look is unchanged.
    var trueSpectrum: Bool = false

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
                glow(shape, time: time)
                if style.rainbowRing > 0 { rainbow(shape, time: time) }
                body(shape)
                interior(shape, time: time)
                if style.rimInnerGlow > 0 { rimBleed(shape, time: time) }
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
    private func glow(_ shape: LiquidBlob, time: Double) -> some View {
        let mix = max(0, min(1, style.rainbowGlow))
        let spread = style.rainbowGlowSpread
        let band = AngularGradient(
            gradient: Gradient(colors: spectrumColors),
            center: .center,
            angle: .degrees(Self.wrapped(time * (360 / style.rainbowGlowSecondsPerTurn))))

        return ZStack {
            // The original bloom, faded out as the spectrum takes over. Same
            // blurs, same scales, same opacities — only what is being blurred
            // changes, so the falloff he liked is preserved exactly.
            if mix < 1 {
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
                .opacity(1 - mix)
            }

            if mix > 0 {
                ZStack {
                    shape.fill(band)
                        .blur(radius: size * 0.40 * spread)
                        .scaleEffect(1.30)
                        .opacity(0.85 * style.glow)

                    shape.fill(band)
                        .blur(radius: size * 0.16 * spread)
                        .scaleEffect(1.08)
                        .opacity(0.55 * style.glow)
                }
                .opacity(mix)
            }
        }
        .allowsHitTesting(false)
    }

    private var spectrumColors: [Color] {
        [
            Color(red: 1.00, green: 0.24, blue: 0.36),
            Color(red: 1.00, green: 0.72, blue: 0.20),
            Color(red: 0.52, green: 1.00, blue: 0.44),
            Color(red: 0.24, green: 0.86, blue: 1.00),
            Color(red: 0.46, green: 0.36, blue: 1.00),
            Color(red: 1.00, green: 0.24, blue: 0.36),
        ]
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
    private func interior(_ shape: LiquidBlob, time: Double) -> some View {
        let mix = max(0, min(1, style.rainbowInterior))

        func radial(_ colour: Color) -> RadialGradient {
            RadialGradient(
                stops: [
                    .init(color: colour.opacity(0.80 * style.density), location: 0.00),
                    .init(color: colour.opacity(0.26 * style.density), location: 0.42),
                    .init(color: .clear,                               location: 0.88),
                ],
                center: UnitPoint(x: 0.5, y: 0.58),
                startRadius: 0,
                endRadius: size * 0.62)
        }

        return ZStack {
            if mix < 1 {
                shape.fill(radial(style.tint)).opacity(1 - mix)
            }
            if mix > 0 {
                // The spectrum, cut to exactly the same radial falloff by using
                // a white version of that gradient as a mask — so the shape of
                // the inner glow is untouched and only its colour changes.
                shape
                    .fill(AngularGradient(
                        gradient: Gradient(colors: spectrumColors),
                        center: .center,
                        angle: .degrees(Self.wrapped(time * (360 / style.rainbowGlowSecondsPerTurn)))))
                    .mask(shape.fill(radial(.white)))
                    .opacity(mix)
            }
        }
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
        let spectrum = style.rimWhite
        ? AngularGradient(gradient: Gradient(colors: [.white, .white]),
                          center: .center, angle: .degrees(0))
        : AngularGradient(
            gradient: Gradient(colors: [
                Color(red: 1.00, green: 0.24, blue: 0.36),
                Color(red: 1.00, green: 0.72, blue: 0.20),
                Color(red: 0.52, green: 1.00, blue: 0.44),
                Color(red: 0.24, green: 0.86, blue: 1.00),
                Color(red: 0.46, green: 0.36, blue: 1.00),
                Color(red: 1.00, green: 0.24, blue: 0.36),
            ]),
            center: .center,
            angle: .degrees(style.trueSpectrum
                            ? Self.wrapped(time * style.spin)
                            : time * style.spin))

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

    /// A rainbow band around the outside, added on top of the object's own
    /// glow rather than replacing it. Every layer sits at one radius and differs
    /// only in width, blur and opacity, so the falloff is a single curve.
    private func rainbow(_ shape: LiquidBlob, time: Double) -> some View {
        let angle = Angle.degrees(Self.wrapped(time * (360 / style.rainbowSecondsPerTurn)))
        let band = AngularGradient(
            gradient: Gradient(colors: [
                Color(red: 1.00, green: 0.24, blue: 0.36),
                Color(red: 1.00, green: 0.72, blue: 0.20),
                Color(red: 0.52, green: 1.00, blue: 0.44),
                Color(red: 0.24, green: 0.86, blue: 1.00),
                Color(red: 0.46, green: 0.36, blue: 1.00),
                Color(red: 1.00, green: 0.24, blue: 0.36),
            ]),
            center: .center, angle: angle)

        return ZStack {
            shape.stroke(band, lineWidth: size * 0.36)
                .blur(radius: size * 0.30)
                .opacity(0.32 * style.rainbowRing)

            shape.stroke(band, lineWidth: size * 0.22)
                .blur(radius: size * 0.14)
                .opacity(0.48 * style.rainbowRing)

            shape.stroke(band, lineWidth: size * 0.062)
                .blur(radius: size * 0.018)
                .opacity(0.95 * style.rainbowRing)
        }
        .scaleEffect(1.20)
        .blendMode(.plusLighter)
        .allowsHitTesting(false)
    }

    static func wrapped(_ degrees: Double) -> Double {
        let d = degrees.truncatingRemainder(dividingBy: 360)
        return d < 0 ? d + 360 : d
    }

    /// The colour outside the glass carried a little way back in past the edge.
    ///
    /// Angular for the hue, so the colour bleeding in at any point matches the
    /// glow immediately outside it; radial for the falloff, so it is brightest
    /// against the rim and gone before the middle.
    private func rimBleed(_ shape: LiquidBlob, time: Double) -> some View {
        let reach = max(0.05, min(1, style.rimInnerGlowReach))
        let inner = 1 - reach   // where the bleed starts, as a fraction of radius

        return shape
            .fill(AngularGradient(
                gradient: Gradient(colors: spectrumColors),
                center: .center,
                angle: .degrees(Self.wrapped(time * (360 / style.rainbowGlowSecondsPerTurn)))))
            .mask(
                shape.fill(RadialGradient(
                    stops: [
                        .init(color: .clear,                location: inner),
                        .init(color: .white.opacity(0.35),  location: inner + reach * 0.55),
                        .init(color: .white,                location: 1.0),
                    ],
                    center: .center,
                    startRadius: 0,
                    endRadius: size * 0.5))
            )
            .blur(radius: size * 0.04)
            .opacity(style.rimInnerGlow)
            .blendMode(.plusLighter)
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
