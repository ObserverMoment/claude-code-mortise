import SwiftUI

struct TerminalView: NSViewRepresentable {
  let session: TerminalSession

  func makeNSView(context: Context) -> TerminalSurfaceView {
    TerminalSurfaceView(session: session)
  }

  func updateNSView(_ view: TerminalSurfaceView, context: Context) {}
}
