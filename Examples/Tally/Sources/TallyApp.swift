import SwiftUI

struct TallyApp: App {
  private static let sidebarWidth: CGFloat = 240
  private static let minimumWindowSize = CGSize(width: 900, height: 520)

  @State private var model = TallyModel()

  var body: some Scene {
    Window("Tally", id: "tally") {
      HStack(spacing: 0) {
        CountView(count: model.count, agentState: model.terminal.agentState)
          .frame(width: Self.sidebarWidth)

        TerminalView(session: model.terminal)
      }
      .frame(minWidth: Self.minimumWindowSize.width, minHeight: Self.minimumWindowSize.height)
      .onReceive(NotificationCenter.default.publisher(for: NSApplication.willTerminateNotification)) { _ in
        model.stop()
      }
    }

    Window("Headless", id: "headless") {
      HeadlessWindow()
    }
  }
}
