import SwiftUI

// ---------------------------------------------------------------------------
// Glass.
//
// A reusable shell rather than a one-off decoration: every property that makes
// it read as glass is a number on GlassStyle, so the same object can be a 30pt
// indicator or a 300pt hero without being rebuilt.
//
// What actually sells glass, in the order it matters:
//
//   1. Sheen     - a broad soft highlight across the upper half, where the dome
//                  faces the sky. This is the single strongest tell, and it is
//                  the one most fake glass leaves out.
//   2. Bounce    - a warm arc low inside the body: light that went through,
//                  hit the far wall and came back. It is what makes the object
//                  look solid rather than like a hole.
//   3. Absorption- the rim darkens, because light meeting it at a grazing angle
//                  turns back inside instead of passing through.
//   4. Fringe    - the faintest separation of colour at the rim, cool on one
//                  side and warm on the other. Real dispersion at small sizes
//                  is a hair of cyan and magenta, not a spectrum. A full
//                  rainbow travelling the edge reads as an LED, not as glass.
//   5. Edge      - one hairline of near-white, and only on the lit side. A
//                  bright ring all the way round reads as a stroke.
//
// The shape is a plain circle. An outline that wanders looks like a blob rather
// than like glass, so nothing here moves except the breathing of the light.
//
// Note on the implementation: the physically correct version of this bends what
// is behind it per colour channel, which needs a fragment shader. That shader
// exists at App/Shaders/LiquidGlass.metal and is waiting on the Metal compiler,
// which ships with Xcode and not with the Command Line Tools. This file is the
// toolchain-free build: everything except true refraction.
// ---------------------------------------------------------------------------

/// Every knob the look has. Everything is a fraction of the object's own size,
/// so a style tuned at 30pt still holds at 300pt.
struct GlassStyle {
    /// Colour of the light inside the body and of the glow behind it.
    var tint: Color = .orange
    /// How much colour the body holds. 0 is water, 1 is stained glass.
    var density: Double = 0.42
    /// The broad highlight across the upper half. The main tell.
    var sheen: Double = 0.55
    /// Light that passed through and bounced off the inside of the far wall.
    var bounce: Double = 0.45
    /// Colour separation at the rim. Keep this low — it is a hint, not a hue.
    var fringe: Double = 0.30
    /// The hairline on the lit side.
    var edge: Double = 0.45
    /// Brightness of the tinted outline around the whole rim. This is the one
    /// thing that draws the object, so it carries more weight than anything
    /// else here — a glass shape with no defined edge stops reading as an
    /// object and starts reading as a smudge.
    var rim: Double = 0.85
    /// The bloom sitting behind the glass.
    var glow: Double = 0.7

    static let indicator = GlassStyle()
}

/// The glass object. Anything passed as `content` sits inside the body, under
/// the sheen and the rim, so it is lit by the glass rather than drawn on top
/// of it.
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
        ZStack {
            glow
            body_
            interior
            content()
            bounce
            absorption
            fringe
            sheen
            rim
            edge
        }
        .frame(width: size, height: size)
    }

    /// Wide and weak rather than tight and bright: a tight halo reads as a
    /// drawn ring around the object, a wide one reads as the room being lit.
    private var glow: some View {
        Circle()
            .fill(style.tint)
            .blur(radius: size * 0.52)
            .scaleEffect(1.45)
            .opacity(0.6 * style.glow)
            .allowsHitTesting(false)
    }

    /// Real translucency. Over a transparent panel the material samples the
    /// desktop, so the body carries what is actually behind the window.
    private var body_: some View {
        ZStack {
            Circle().fill(.ultraThinMaterial)
            Circle().fill(Color(red: 0.05, green: 0.05, blue: 0.07).opacity(0.45))
        }
    }

    /// Colour held in the body, thickest low and centre, gone well before the
    /// rim so the rim can do its own work.
    private var interior: some View {
        Circle()
            .fill(RadialGradient(
                stops: [
                    .init(color: style.tint.opacity(0.85 * style.density), location: 0.00),
                    .init(color: style.tint.opacity(0.28 * style.density), location: 0.45),
                    .init(color: .clear,                                   location: 0.90),
                ],
                center: UnitPoint(x: 0.5, y: 0.60),
                startRadius: 0,
                endRadius: size * 0.60))
            .blur(radius: size * 0.07)
    }

    /// The arc low inside the body. Warm, wide, and soft — it is light that has
    /// been through the whole thickness of the glass, so it has no hard edge.
    private var bounce: some View {
        Circle()
            .trim(from: 0.06, to: 0.44)
            .stroke(style.tint, style: StrokeStyle(lineWidth: size * 0.11, lineCap: .round))
            .blur(radius: size * 0.075)
            .opacity(style.bounce)
            .blendMode(.plusLighter)
            .padding(size * 0.10)
            .allowsHitTesting(false)
    }

    /// Light meeting the rim at a grazing angle turns back inside.
    private var absorption: some View {
        Circle()
            .fill(RadialGradient(
                stops: [
                    .init(color: .clear,               location: 0.58),
                    .init(color: .black.opacity(0.22), location: 0.88),
                    .init(color: .black.opacity(0.50), location: 1.00),
                ],
                center: .center,
                startRadius: 0,
                endRadius: size * 0.5))
    }

    /// Two rim strokes pulled a fraction of a point apart in opposite
    /// directions, cool one way and warm the other. That offset is literally
    /// what channel separation is, and at this scale it is all that is visible
    /// of it — which is why it has to stay faint.
    private var fringe: some View {
        let width = max(0.6, size * 0.035)
        let shift = max(0.35, size * 0.018)

        return ZStack {
            Circle()
                .strokeBorder(Color(red: 0.30, green: 0.85, blue: 1.00), lineWidth: width)
                .offset(x: -shift, y: -shift)
            Circle()
                .strokeBorder(Color(red: 1.00, green: 0.35, blue: 0.65), lineWidth: width)
                .offset(x: shift, y: shift)
        }
        .blur(radius: size * 0.022)
        .opacity(style.fringe)
        .blendMode(.plusLighter)
        .allowsHitTesting(false)
    }

    /// The dome facing the sky. Broad, soft, sitting high and slightly left,
    /// falling off long before it reaches the rim.
    private var sheen: some View {
        Ellipse()
            .fill(LinearGradient(
                stops: [
                    .init(color: .white.opacity(0.85), location: 0.00),
                    .init(color: .white.opacity(0.18), location: 0.55),
                    .init(color: .clear,               location: 1.00),
                ],
                startPoint: .top, endPoint: .bottom))
            .frame(width: size * 0.60, height: size * 0.42)
            .offset(x: -size * 0.04, y: -size * 0.20)
            .blur(radius: size * 0.075)
            .opacity(style.sheen)
            .blendMode(.plusLighter)
            .allowsHitTesting(false)
    }

    /// The outline. Three passes, exactly the treatment the dictation pill
    /// wears, so all the app's states still read as one object: a crisp tinted
    /// edge, a tight blurred stroke sitting just outside it, and a wide soft
    /// halo. The crisp pass is the one doing the work — the blurred passes only
    /// stop it looking like a drawn line.
    private var rim: some View {
        ZStack {
            Circle().strokeBorder(style.tint.opacity(0.90), lineWidth: max(0.7, size * 0.030))
            Circle().stroke(style.tint.opacity(0.70), lineWidth: max(1.0, size * 0.048))
                .blur(radius: size * 0.075)
            Circle().stroke(style.tint.opacity(0.40), lineWidth: max(1.5, size * 0.090))
                .blur(radius: size * 0.22)
        }
        .opacity(style.rim)
        .allowsHitTesting(false)
    }

    /// One white hairline, only where the light is. Sits on top of the tinted
    /// rim so the lit side of the object is hotter than the rest of it.
    private var edge: some View {
        Circle()
            .trim(from: 0.56, to: 0.86)
            .stroke(
                LinearGradient(
                    colors: [.white.opacity(0), .white.opacity(0.95), .white.opacity(0)],
                    startPoint: .bottomLeading, endPoint: .topTrailing),
                style: StrokeStyle(lineWidth: max(0.6, size * 0.028), lineCap: .round))
            .blur(radius: size * 0.012)
            .padding(max(0.5, size * 0.015))
            .opacity(style.edge)
            .blendMode(.plusLighter)
            .allowsHitTesting(false)
    }
}
