#include <metal_stdlib>
#include <SwiftUI/SwiftUI_Metal.h>

using namespace metal;

// ---------------------------------------------------------------------------
// Liquid glass.
//
// A lens laid over whatever the view already drew. Four things stacked, in the
// order light actually meets them:
//
//   1. Refraction  - the body bends what is behind it, and the bend is almost
//                    nothing in the middle and steep at the rim, the way a
//                    thick drop of glass behaves.
//   2. Dispersion  - red, green and blue are bent by slightly different
//                    amounts, so the bent content splits into colour exactly
//                    where the bend is strongest. This is the rainbow.
//   3. Reflection  - a specular crescent from one light, plus a thin bright
//                    edge where the surface turns away fastest.
//   4. Absorption  - the rim darkens, because at a grazing angle light is
//                    reflected back inside rather than passing through.
//
// The shape is a circle whose radius wobbles slowly. That wobble is the whole
// difference between "glass" and "liquid glass" — a perfectly round lens reads
// as a lens, a breathing one reads as a drop.
// ---------------------------------------------------------------------------

// A cheap, smooth sweep through the visible spectrum. Three cosines a third of
// a turn apart is not physically a wavelength curve, but at a few pixels wide
// nothing more accurate is distinguishable.
static inline half3 spectrum(float t) {
    float3 c = 0.5 + 0.5 * cos(6.2831853 * (fract(t) + float3(0.00, 0.33, 0.67)));
    return half3(c);
}

[[ stitchable ]] half4 liquidGlass(
    float2 position,
    SwiftUI::Layer layer,
    float2 size,
    float time,
    float refraction,   // how far the rim drags the content, in points
    float dispersion,   // how far apart the three channels are pulled
    float rimSpectrum,  // strength of the rainbow band at the rim
    float wobble,       // how much the outline breathes
    float specular,     // strength of the highlight and the bright edge
    half4 tint)         // colour and density of the glass body itself
{
    float2 half_size = size * 0.5;
    float2 uv        = (position - half_size) / half_size;   // -1 .. 1
    float  r         = length(uv);
    float  angle     = atan2(uv.y, uv.x);

    // --- shape -------------------------------------------------------------
    // Two slow harmonics at different speeds never line up, so the outline
    // never visibly repeats.
    float wob = wobble * (sin(angle * 3.0 + time * 0.85) * 0.60 +
                          sin(angle * 5.0 - time * 0.55) * 0.40);
    float R   = 0.97 + wob;

    // One pixel of antialiasing, expressed in the same -1..1 space as r.
    float aa   = 1.5 / max(half_size.x, half_size.y);
    float mask = 1.0 - smoothstep(R - aa, R + aa, r);
    if (mask <= 0.001) { return half4(0.0h); }

    float rn  = clamp(r / R, 0.0, 1.0);          // 0 centre, 1 rim
    float2 dir = (r > 1e-5) ? uv / r : float2(0.0);

    // --- refraction --------------------------------------------------------
    // Cubed so the middle stays honest and the bend piles up in the last
    // third, which is where a real lens does its work.
    float  lens = pow(rn, 3.0);
    float2 off  = dir * lens * refraction;

    // Sampling toward the centre, never outward, so the rim can never reach
    // past the shape and pull in transparent pixels.
    half4 sR = layer.sample(position - off * (1.0 + dispersion));
    half4 sG = layer.sample(position - off);
    half4 sB = layer.sample(position - off * (1.0 - dispersion));

    half3 rgb = half3(sR.r, sG.g, sB.b);
    half  a   = (sR.a + sG.a + sB.a) / 3.0h;

    // --- body --------------------------------------------------------------
    // Enough of its own colour that the shell still reads as glass where there
    // is nothing behind it to bend.
    half bodyA = tint.a * (half)(0.08 + 0.30 * pow(rn, 4.0));
    rgb += tint.rgb * bodyA;
    a    = clamp(a + bodyA, 0.0h, 1.0h);

    // --- absorption at the rim --------------------------------------------
    rgb *= (half)(1.0 - 0.32 * smoothstep(0.78, 1.0, rn));

    // --- dispersion band ---------------------------------------------------
    // The channel split above only shows colour where the content behind has
    // contrast. This adds the fringe unconditionally, so the rim is always
    // prismatic even over an even field.
    float band  = pow(smoothstep(0.52, 1.0, rn), 2.5);
    half3 fringe = spectrum(rn * 1.7 + angle * 0.09 + time * 0.04);
    rgb += fringe * (half)(band * rimSpectrum);
    a    = clamp(a + (half)(band * rimSpectrum * 0.55), 0.0h, 1.0h);

    // --- reflection --------------------------------------------------------
    // One light, up and to the left. SwiftUI's y runs down the screen, so the
    // upward direction is negative.
    float2 L       = normalize(float2(-0.55, -0.83));
    float  lambert = clamp(dot(dir, L), 0.0, 1.0);
    float  crescent = pow(lambert, 3.0) * pow(smoothstep(0.60, 1.0, rn), 2.0);

    // The hairline where the surface turns away fastest.
    float edge = smoothstep(0.90, 0.995, rn) * (1.0 - smoothstep(0.995, 1.0, rn));

    float hi = (crescent * 0.85 + edge * 0.55) * specular;
    rgb += half3((half)hi);
    a    = clamp(a + (half)(hi * 0.9), 0.0h, 1.0h);

    return half4(rgb, a) * (half)mask;
}
