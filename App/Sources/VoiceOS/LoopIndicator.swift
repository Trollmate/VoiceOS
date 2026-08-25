import AppKit
import SwiftUI

/// A small bubble that shows the conversation loop is alive.
///
/// The point is the motion. A static dot cannot tell you whether the loop is
/// running or has quietly died, so the glow travels continuously around the
/// edge: if it stops turning, something is wrong.
final class LoopIndicatorController {
    static let shared = LoopIndicatorController()

    private var panel: NSPanel?
    private let model = LoopIndicatorModel()

    private init() {}

    func show() {
        DispatchQueue.main.async {
            if self.panel == nil { self.makePanel() }
            self.position()
            self.panel?.alphaValue = 0
            self.panel?.orderFrontRegardless()
            NSAnimationContext.runAnimationGroup { context in
                context.duration = 0.2
                self.panel?.animator().alphaValue = 1
            }
        }
    }

    func hide() {
        DispatchQueue.main.async {
            guard let panel = self.panel else { return }
            NSAnimationContext.runAnimationGroup({ context in
                context.duration = 0.2
                panel.animator().alphaValue = 0
            }, completionHandler: { panel.orderOut(nil) })
        }
    }

    func update(state: ConversationController.State) {
        DispatchQueue.main.async { self.model.state = state }
    }

    func setLoop(_ isLoop: Bool) {
        DispatchQueue.main.async { self.model.isLoop = isLoop }
    }

    func pushLevel(_ level: Float) {
        DispatchQueue.main.async { self.model.pushLevel(level) }
    }

    /// Flashes a result in the pill, then clears it. Shows the pill first if it
    /// is not already up, so a message is never lost.
    func flash(_ flash: LoopFlash, for seconds: TimeInterval = 1.6) {
        DispatchQueue.main.async {
            if self.panel == nil || self.panel?.isVisible != true { self.show() }
            self.model.flash = flash

            DispatchQueue.main.asyncAfter(deadline: .now() + seconds) {
                guard self.model.flash == flash else { return }
                self.model.flash = .none
                if !ConversationController.shared.isActive { self.hide() }
            }
        }
    }

    private func makePanel() {
        let panel = NSPanel(
            contentRect: NSRect(x: 0, y: 0, width: 280, height: 96),
            styleMask: [.borderless, .nonactivatingPanel],
            backing: .buffered,
            defer: false
        )
        panel.level = .statusBar
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hasShadow = false
        panel.ignoresMouseEvents = true
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
        panel.hidesOnDeactivate = false

        let host = NSHostingView(rootView: LoopIndicatorView(model: model))
        host.frame = panel.contentRect(forFrameRect: panel.frame)
        panel.contentView = host
        self.panel = panel
    }

    /// Centred and low, where the dictation pill sits.
    private func position() {
        guard let panel, let screen = NSScreen.main else { return }
        let frame = screen.visibleFrame
        panel.setFrameOrigin(NSPoint(x: frame.midX - panel.frame.width / 2,
                                     y: frame.minY))
    }
}

/// A short-lived message shown in the pill itself, the way the dictation pill
/// shows "No speech detected" — rather than a separate banner appearing beside it.
enum LoopFlash: Equatable {
    case none
    case done
    case error(String)
}

final class LoopIndicatorModel: ObservableObject {
    @Published var state: ConversationController.State = .listening
    @Published var flash: LoopFlash = .none
    /// Which hands-free mode is running, so the pill can say which one it is.
    @Published var isLoop = false
    @Published var levels: [Float] = Array(repeating: 0, count: OverlayModel.barCount)

    func pushLevel(_ raw: Float) {
        let boosted = min(1, pow(raw * 14, 0.7))
        levels.removeFirst()
        levels.append(boosted)
    }
}

/// One shape with two forms. Listening, it is a wide pill showing the live mic
/// level. Once the dictation is sent it shrinks into a small circle with a glow
/// turning around its rim, and stays that way until the reply hands the turn
/// back — at which point it opens out into the pill again.
///
/// Deliberately one view rather than two panels: the change of shape is the
/// signal, and two things appearing and disappearing would not read as one
/// state becoming another.
/// One shape with two forms, wearing exactly the same glow as the dictation
/// pill so all three read as the same object in different states.
///
/// Listening, it is a wide pill showing the live mic level. Once the dictation
/// is sent it shrinks into a circle with a single arc turning around its rim,
/// and stays that way until the reply hands the turn back.
struct LoopIndicatorView: View {
    @ObservedObject var model: LoopIndicatorModel

    @State private var breathing = false

    private var isListening: Bool { model.state == .listening && model.flash == .none }

    /// The glow carries the meaning, exactly as it does on the dictation pill.
    /// Waiting on a reply is orange — the same orange the dictation pill uses
    /// when it has something to say — so a glance tells you whether it is
    /// listening to you or working.
    private var tint: Color {
        switch model.flash {
        case .error: return .orange
        case .done: return Color(red: 0.35, green: 0.85, blue: 0.55)
        case .none: return isListening ? .accentColor : .orange
        }
    }

    private var isFlashing: Bool { model.flash != .none }

    /// Smaller than the pill on purpose: it is a waiting state, not the
    /// main event.
    private var bubbleSize: CGFloat { 30 }

    /// How fast the spectrum travels the rim, in degrees per second.
    private var spin: Double { model.state == .thinking ? 26 : 14 }

    /// Seconds per turn of the comet. Faster while transcribing than while
    /// waiting on a reply, but never stopped while a mode is on — that is what
    /// makes a stall visible.
    private var period: Double { model.state == .thinking ? 1.1 : 2.2 }

    private var width: CGFloat {
        switch model.flash {
        case .error(let message): return min(340, 58 + CGFloat(message.count) * 6.6)
        case .done: return 48
        case .none: return isListening ? 156 : bubbleSize
        }
    }

    private var height: CGFloat { isFlashing ? 28 : (isListening ? 28 : bubbleSize) }

    /// The waiting form: a small circle rather than the wide pill.
    private var isBubble: Bool { !isListening && !isFlashing }

    /// The glass breathes with the same rhythm the pill's halo does, so the two
    /// still read as one object in different states. Brighter and more
    /// prismatic on the in-breath, which is what makes it look lit from inside
    /// rather than painted.
    private var glassStyle: GlassStyle {
        GlassStyle(tint: tint,
                   dispersion: breathing ? 1.00 : 0.78,
                   density: 0.26,
                   specular: 0.9,
                   wobble: 0,
                   glow: breathing ? 0.95 : 0.62,
                   spin: spin,
                   sheenSpin: -20)
    }

    var body: some View {
        ZStack {
            if isBubble {
                // Waiting is the one state that is a shape rather than a
                // readout, so it is the one state that can afford to be glass.
                // The glow sits behind the body and carries the body's own
                // wandering outline, not a generic circular halo.
                LiquidGlassOrb(size: bubbleSize, style: glassStyle)
                    .animation(.easeInOut(duration: 1.8).repeatForever(autoreverses: true),
                               value: breathing)

                comet
            } else {
                // The dictation pill's treatment, unchanged: opaque near-black
                // centre, a black shadow for depth, an accent shadow for the glow.
                Capsule()
                    .fill(Color(red: 0.04, green: 0.04, blue: 0.05))
                    .shadow(color: .black.opacity(0.45), radius: 10, y: 4)
                    .shadow(color: tint.opacity(breathing ? 0.55 : 0.3),
                            radius: breathing ? 13 : 8)

                glowRing

                content
            }
        }
        .frame(width: width, height: height)
        .animation(.spring(response: 0.42, dampingFraction: 0.8), value: isListening)
        .animation(.spring(response: 0.42, dampingFraction: 0.8), value: model.flash)
        // Bottom-anchored with the same 12pt gap the dictation pill uses, so the
        // two sit at exactly the same height. The panel is tall enough that the
        // halo is not clipped at the top or bottom.
        .frame(width: 280, height: 96, alignment: .bottom)
        .padding(.bottom, 12)
        .onAppear { breathing = true }
    }

    /// Crisp accent edge, a tight blurred stroke just outside it, and a wide
    /// soft halo that breathes. Copied from the pill deliberately.
    private var glowRing: some View {
        ZStack {
            Capsule().strokeBorder(tint.opacity(0.85), lineWidth: 1)
            Capsule().stroke(tint.opacity(0.7), lineWidth: 1.5).blur(radius: 3)
            Capsule().stroke(tint.opacity(breathing ? 0.45 : 0.22), lineWidth: 3)
                .blur(radius: 9)
        }
        .animation(.easeInOut(duration: 1.6).repeatForever(autoreverses: true), value: breathing)
        .allowsHitTesting(false)
    }

    /// A single arc travelling the rim, well under the strength of the glass
    /// it sits on.
    ///
    /// What made it read as a worm was never its brightness — it was that the
    /// arc was short and hard-edged. So the shape is what got fixed: the tail
    /// is nearly three times longer, and both passes are blurred wider than
    /// their own line width, which removes the sides of the stroke and leaves
    /// a smear of light with the same motion. The brightness stays up, because
    /// its whole job is to prove the loop has not quietly died and it has to
    /// be legible against a lit rim to do that.
    ///
    /// The choppiness came from animating the gradient's own angle: SwiftUI had
    /// to rebuild the gradient, and two blurred strokes on top of it, on every
    /// frame. This draws the arc once and rotates it, which is a transform the
    /// GPU does, and drives it from the display link so it cannot stutter
    /// between animation cycles.
    private var comet: some View {
        TimelineView(.animation) { timeline in
            let seconds = timeline.date.timeIntervalSinceReferenceDate
            let turn = (seconds.truncatingRemainder(dividingBy: period)) / period

            ZStack {
                arc(lineWidth: 1.3, opacity: 1.00).blur(radius: 1.1)
                arc(lineWidth: 3.0, opacity: 0.75).blur(radius: 4.2)
            }
            .rotationEffect(.degrees(turn * 360))
        }
        .frame(width: bubbleSize, height: bubbleSize)
        .blendMode(.plusLighter)
        .allowsHitTesting(false)
    }

    private func arc(lineWidth: CGFloat, opacity: Double) -> some View {
        Circle()
            .strokeBorder(
                AngularGradient(
                    gradient: Gradient(stops: [
                        .init(color: .clear,                         location: 0.000),
                        .init(color: tint.opacity(0.06 * opacity),   location: 0.080),
                        .init(color: tint.opacity(0.15 * opacity),   location: 0.240),
                        .init(color: tint.opacity(0.30 * opacity),   location: 0.400),
                        .init(color: tint.opacity(0.52 * opacity),   location: 0.520),
                        .init(color: tint.opacity(0.80 * opacity),   location: 0.600),
                        .init(color: .white.opacity(0.90 * opacity), location: 0.640),
                        .init(color: tint.opacity(0.00),             location: 0.690),
                        .init(color: .clear,                         location: 1.000),
                    ]),
                    center: .center
                ),
                lineWidth: lineWidth
            )
    }

    @ViewBuilder
    private var content: some View {
        switch model.flash {
        case .done:
            Image(systemName: "checkmark")
                .font(.system(size: 13, weight: .semibold))
                .foregroundStyle(tint)
                .transition(.opacity)

        case .error(let message):
            HStack(spacing: 7) {
                Image(systemName: "exclamationmark.triangle.fill")
                    .font(.system(size: 11, weight: .semibold))
                    .foregroundStyle(.orange)
                Text(message)
                    .font(.system(size: 12, weight: .medium))
                    .foregroundStyle(.white.opacity(0.92))
                    .lineLimit(1)
                    .fixedSize(horizontal: true, vertical: false)
            }
            .transition(.opacity)

        case .none:
            liveContent
        }
    }

    @ViewBuilder
    private var liveContent: some View {
        if isListening {
            HStack(spacing: 7) {
                // Looping arrows mean the turn comes back to you automatically;
                // a plain mic means this is one dictation you will send yourself.
                Image(systemName: model.isLoop ? "arrow.triangle.2.circlepath" : "mic.fill")
                    .font(.system(size: model.isLoop ? 10 : 9, weight: .semibold))
                    .foregroundStyle(Color.accentColor.opacity(0.9))

                WaveformView(levels: model.levels)
                    .frame(width: 104)
            }
            .transition(.opacity)
        } else {
            // A faint core, well under the arc so the eye follows the arc.
            Circle()
                .fill(tint.opacity(0.45))
                .frame(width: 3, height: 3)
                .transition(.opacity)
        }
    }
}
