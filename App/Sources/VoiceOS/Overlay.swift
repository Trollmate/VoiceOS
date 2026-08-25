import AppKit
import SwiftUI

enum OverlayState: Equatable {
    case hidden
    case listening
    case processing
    case done
    case error(String)
}

final class OverlayModel: ObservableObject {
    @Published var state: OverlayState = .hidden
    @Published var levels: [Float] = Array(repeating: 0, count: OverlayModel.barCount)

    static let barCount = 26

    func pushLevel(_ raw: Float) {
        // Perceptual boost: mic RMS for speech sits around 0.01-0.2.
        let boosted = min(1, pow(raw * 14, 0.7))
        levels.removeFirst()
        levels.append(boosted)
    }

    func resetLevels() {
        levels = Array(repeating: 0, count: Self.barCount)
    }
}

/// Borderless floating panel pinned bottom-center of the active screen.
final class OverlayController {
    let model = OverlayModel()
    private var panel: NSPanel?

    func show(_ state: OverlayState) {
        model.state = state
        if panel == nil { makePanel() }
        position()
        panel?.alphaValue = 0
        panel?.orderFrontRegardless()
        NSAnimationContext.runAnimationGroup { ctx in
            ctx.duration = 0.18
            panel?.animator().alphaValue = 1
        }
    }

    func update(_ state: OverlayState) {
        model.state = state
    }

    func hide(after delay: TimeInterval = 0) {
        DispatchQueue.main.asyncAfter(deadline: .now() + delay) { [weak self] in
            guard let self, let panel = self.panel else { return }
            NSAnimationContext.runAnimationGroup({ ctx in
                ctx.duration = 0.25
                panel.animator().alphaValue = 0
            }, completionHandler: {
                panel.orderOut(nil)
                self.model.state = .hidden
                self.model.resetLevels()
            })
        }
    }

    private func makePanel() {
        let panel = NSPanel(
            contentRect: NSRect(x: 0, y: 0, width: 320, height: 84),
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

        let host = NSHostingView(rootView: OverlayView(model: model))
        host.frame = panel.contentRect(forFrameRect: panel.frame)
        panel.contentView = host
        self.panel = panel
    }

    private func position() {
        guard let panel, let screen = NSScreen.main else { return }
        let frame = screen.visibleFrame
        let x = frame.midX - panel.frame.width / 2
        let y = frame.minY // pill sits 36pt above window bottom via padding
        panel.setFrameOrigin(NSPoint(x: x, y: y))
    }
}

struct OverlayView: View {
    @ObservedObject var model: OverlayModel

    /// Slow breathing on the glow. Enough to read as alive, not enough to pull
    /// the eye away from what is being typed underneath it.
    @State private var breathing = false

    private var isLive: Bool {
        model.state != .hidden
    }

    var body: some View {
        VStack {
            Spacer()
            content
                .frame(height: 28)
                .padding(.horizontal, 15)
                .background(
                    // Opaque and near-black: the glow must never wash through
                    // the middle, only sit around the edge.
                    Capsule()
                        .fill(Color(red: 0.04, green: 0.04, blue: 0.05))
                        .shadow(color: .black.opacity(0.45), radius: 10, y: 4)
                        .shadow(color: glowColor.opacity(isLive ? (breathing ? 0.55 : 0.3) : 0),
                                radius: breathing ? 13 : 8)
                )
                .overlay(glowRing)
                .animation(.spring(response: 0.35, dampingFraction: 0.8), value: model.state)
        }
        .padding(.bottom, 12)  // sits low, out of the way of whatever is being typed
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .onAppear { breathing = true }
    }

    /// The glow carries the meaning: orange when something went wrong, green
    /// when a dictation landed, accent while working.
    private var glowColor: Color {
        switch model.state {
        case .error: return .orange
        case .done: return Color(red: 0.35, green: 0.85, blue: 0.55)
        default: return .accentColor
        }
    }

    /// The glow is drawn as strokes on the outline, never as a fill, so the
    /// middle of the pill stays black and only the edge lights up.
    @ViewBuilder
    private var glowRing: some View {
        ZStack {
            Capsule()
                .strokeBorder(glowColor.opacity(isLive ? 0.85 : 0.12), lineWidth: 1)

            if isLive {
                Capsule()
                    .stroke(glowColor.opacity(0.7), lineWidth: 1.5)
                    .blur(radius: 3)

                Capsule()
                    .stroke(glowColor.opacity(breathing ? 0.45 : 0.22), lineWidth: 3)
                    .blur(radius: 9)
            }
        }
        .animation(.easeInOut(duration: 1.6).repeatForever(autoreverses: true), value: breathing)
        .allowsHitTesting(false)
    }

    @ViewBuilder
    private var content: some View {
        switch model.state {
        case .hidden:
            EmptyView()
        case .listening:
            WaveformView(levels: model.levels)
                .frame(width: 104)
        case .processing:
            ProcessingDots()
                .frame(width: 44)
        case .done:
            Image(systemName: "checkmark")
                .font(.system(size: 13, weight: .semibold))
                .foregroundColor(Color(red: 0.35, green: 0.85, blue: 0.55))
        case .error(let message):
            HStack(spacing: 7) {
                Image(systemName: "exclamationmark.triangle.fill")
                    .font(.system(size: 11, weight: .semibold))
                    .foregroundColor(.orange)
                Text(message)
                    .font(.system(size: 12, weight: .medium))
                    .foregroundColor(.white.opacity(0.92))
                    .lineLimit(1)
                    .fixedSize(horizontal: true, vertical: false)
            }
        }
    }
}

/// Scrolling bar waveform driven by live mic levels, newest on the right.
struct WaveformView: View {
    let levels: [Float]

    var body: some View {
        HStack(spacing: 2) {
            ForEach(levels.indices, id: \.self) { i in
                Capsule()
                    .fill(Color.white.opacity(0.55 + 0.45 * Double(levels[i])))
                    .frame(width: 2, height: max(2.5, CGFloat(levels[i]) * 18))
                    .animation(.linear(duration: 0.08), value: levels[i])
            }
        }
        .frame(height: 20)
    }
}

struct ProcessingDots: View {
    @State private var phase = false

    var body: some View {
        HStack(spacing: 5) {
            ForEach(0..<3, id: \.self) { i in
                Circle()
                    .fill(Color.white.opacity(0.85))
                    .frame(width: 5, height: 5)
                    .scaleEffect(phase ? 1.0 : 0.55)
                    .opacity(phase ? 1.0 : 0.4)
                    .animation(
                        .easeInOut(duration: 0.45)
                            .repeatForever(autoreverses: true)
                            .delay(Double(i) * 0.15),
                        value: phase
                    )
            }
        }
        .onAppear { phase = true }
    }
}
