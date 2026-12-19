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

  public func takeKeyboardFocus() {
    surfaceView.takeKeyboardFocus()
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
    let host = NSView()
    embed(in: host)
    return host
  }

  public func updateNSView(_ host: NSView, context: Context) {
    guard surface.surfaceView.hostedView().superview == nil else { return }

    embed(in: host)
  }

  // A kept surface can be shown by a new view before SwiftUI removes the old one, so each view lets go only of its own.
  public static func dismantleNSView(_ host: NSView, coordinator: ()) {
    for hosted in host.subviews { hosted.removeFromSuperview() }
  }

  private func embed(in host: NSView) {
    let hosted = surface.surfaceView.hostedView()
    hosted.frame = host.bounds
    hosted.autoresizingMask = [.width, .height]
    host.addSubview(hosted)
  }
}
