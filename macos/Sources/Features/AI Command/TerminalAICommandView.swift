import SwiftUI
import GhosttyKit

/// Wrapper view for the AI command overlay in a terminal context.
struct TerminalAICommandView: View {
    /// The surface that this AI command overlay represents.
    let surfaceView: Ghostty.SurfaceView

    /// Set this to true to show the view, this will be set to false if any actions
    /// result in the view disappearing.
    @Binding var isPresented: Bool

    /// The Ghostty app instance.
    @ObservedObject var ghostty: Ghostty.App

    var body: some View {
        ZStack {
            if isPresented {
                GeometryReader { geometry in
                    VStack {
                        Spacer().frame(height: geometry.size.height * 0.15)

                        ResponderChainInjector(responder: surfaceView)
                            .frame(width: 0, height: 0)

                        AICommandView(
                            isPresented: $isPresented,
                            surfaceView: surfaceView,
                            backgroundColor: ghostty.config.backgroundColor,
                            ghostty: ghostty
                        )
                        .zIndex(1) // Ensure it's on top

                        Spacer()
                    }
                    .frame(width: geometry.size.width, height: geometry.size.height, alignment: .top)
                }
            }
        }
        .onChange(of: isPresented) { newValue in
            // When the AI command overlay disappears we need to send focus back to the
            // surface view we were overlaid on top of.
            if !newValue {
                DispatchQueue.main.async {
                    surfaceView.window?.makeFirstResponder(surfaceView)
                }
            }
        }
    }
}

/// This is done to ensure that the given view is in the responder chain.
fileprivate struct ResponderChainInjector: NSViewRepresentable {
    let responder: NSResponder

    func makeNSView(context: Context) -> NSView {
        let dummy = NSView()
        DispatchQueue.main.async {
            dummy.nextResponder = responder
        }
        return dummy
    }

    func updateNSView(_ nsView: NSView, context: Context) {}
}
