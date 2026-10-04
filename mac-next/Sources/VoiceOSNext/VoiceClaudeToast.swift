import AppKit
import SwiftUI

/// A brief floating message, in the same visual language as the pill.
///
/// The speaking shortcuts work while the dashboard is closed, so when one of
/// them cannot do its job there has to be somewhere to say so that is not a
/// modal dialog stealing focus. It sits above the dictation pill rather than
/// over it, so both can be on screen at once.
final class VoiceClaudeToast {
    static let shared = VoiceClaudeToast()

    private var panel: NSPanel?
    private let model = ToastModel()
    private var dismissAfter: DispatchWorkItem?

    private init() {}

    func show(_ message: String, isError: Bool = false) {
        DispatchQueue.main.async { self.present(message, isError: isError) }
    }

    private func present(_ message: String, isError: Bool) {
        dismissAfter?.cancel()

        if panel == nil { makePanel() }
        model.message = message
        model.isError = isError
        position()

        panel?.orderFrontRegardless()
        withAnimation(.spring(response: 0.4, dampingFraction: 0.82)) {
            model.visible = true
        }

        let work = DispatchWorkItem { [weak self] in
            guard let self else { return }
            withAnimation(.easeOut(duration: 0.25)) { self.model.visible = false }
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.3) { self.panel?.orderOut(nil) }
        }
        dismissAfter = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 2.6, execute: work)
    }

    private func makePanel() {
        let panel = NSPanel(
            contentRect: NSRect(x: 0, y: 0, width: 520, height: 92),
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

        let host = NSHostingView(rootView: ToastView(model: model))
        host.frame = panel.contentRect(forFrameRect: panel.frame)
        panel.contentView = host
        self.panel = panel
    }

    /// Centred, and high enough to clear the pill sitting below it.
    private func position() {
        guard let panel, let screen = NSScreen.main else { return }
        let frame = screen.visibleFrame
        panel.setFrameOrigin(NSPoint(x: frame.midX - panel.frame.width / 2,
                                     y: frame.minY + 48))
    }
}

final class ToastModel: ObservableObject {
    @Published var message = ""
    @Published var isError = false
    @Published var visible = false
}

struct ToastView: View {
    @ObservedObject var model: ToastModel
    @State private var breathing = false

    private var tint: Color { model.isError ? .orange : .accentColor }

    var body: some View {
        VStack {
            Spacer()

            HStack(spacing: 9) {
                Image(systemName: model.isError ? "exclamationmark.triangle.fill" : "speaker.wave.2.fill")
                    .font(.system(size: 12, weight: .semibold))
                    .foregroundStyle(tint)

                Text(model.message)
                    .font(.system(size: 12.5, weight: .medium))
                    .foregroundStyle(.white.opacity(0.92))
                    .lineLimit(2)
                    .multilineTextAlignment(.leading)
                    .fixedSize(horizontal: false, vertical: true)
            }
            .padding(.horizontal, 16)
            .padding(.vertical, 9)
            .background(
                // The pill's treatment: opaque near-black, black shadow for
                // depth, a coloured shadow for the glow.
                Capsule()
                    .fill(Color(red: 0.04, green: 0.04, blue: 0.05))
                    .shadow(color: .black.opacity(0.45), radius: 10, y: 4)
                    .shadow(color: tint.opacity(breathing ? 0.5 : 0.28),
                            radius: breathing ? 12 : 8)
            )
            .overlay(
                ZStack {
                    Capsule().strokeBorder(tint.opacity(0.8), lineWidth: 1)
                    Capsule().stroke(tint.opacity(0.6), lineWidth: 1.5).blur(radius: 3)
                }
            )
            .frame(maxWidth: 420)
            .opacity(model.visible ? 1 : 0)
            .scaleEffect(model.visible ? 1 : 0.94)
            .offset(y: model.visible ? 0 : 8)
        }
        .padding(.bottom, 10)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .onAppear { breathing = true }
        .animation(.easeInOut(duration: 1.6).repeatForever(autoreverses: true), value: breathing)
    }
}
