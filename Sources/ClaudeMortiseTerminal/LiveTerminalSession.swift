import AppKit
import ClaudeMortise

extension TerminalSurface: TerminalSessionSurface {}

extension TerminalSession {
  public static func live(toolSocketPath: @escaping @MainActor () -> String?) -> TerminalSession {
    let session = TerminalSession(
      services: Services(toolSocketPath: toolSocketPath) { launch in
        let surface = TerminalSurface(
          launch: TerminalLaunch(
            workingDirectory: launch.workingDirectory,
            command: launch.command,
            commandWrapper: launch.commandWrapper,
            environment: launch.environment))
        surface.takesKeyboardFocusWhenShown = true

        return surface
      })

    NotificationCenter.default.addObserver(
      forName: NSApplication.willTerminateNotification, object: nil, queue: .main
    ) { [session] _ in
      MainActor.assumeIsolated { session.stopWatchingSignals() }
    }

    return session
  }
}
