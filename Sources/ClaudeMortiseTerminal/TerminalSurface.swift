import ClaudeMortise
import SwiftUI

public final class TerminalSurface {
  let surfaceView: GhosttySurfaceView

  public init(launch: TerminalLaunch) {
    surfaceView = GhosttySurfaceView(launch: launch)
  }

  public var takesKeyboardFocusWhenShown: Bool {
    get { surfaceView.takesKeyboardFocusWhenShown }
    set { surfaceView.takesKeyboardFocusWhenShown = newValue }
  }

  public var onClose: (() -> Void)? {
    get { surfaceView.bridge.onClose }
    set { surfaceView.bridge.onClose = newValue }
  }

  // Ghostty reads its resources folder and config once per process, so an app calls this at launch, before any surface.
  public static func prepareProcess(configFile: URL?) {
    GhosttyRuntime.prepareProcess(configFile: configFile)
  }

  public static func setFontSize(matchingAppText appTextPoints: Double) {
    GhosttyRuntime.setFontSize(points: TerminalFontSize.points(matchingAppText: appTextPoints))
  }

  public func runCommandLine(_ commandLine: String) {
    surfaceView.runCommandLine(commandLine)
  }

  public func close() {
    surfaceView.closeSurface()
  }
}

public struct TerminalSurfaceView: NSViewRepresentable {
  private let surface: TerminalSurface

  public init(surface: TerminalSurface) {
    self.surface = surface
  }

  public func makeNSView(context: Context) -> NSView {
    surface.surfaceView.hostedView()
  }

  public func updateNSView(_ view: NSView, context: Context) {}
}
