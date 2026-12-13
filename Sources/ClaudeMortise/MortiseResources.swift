import Foundation

public nonisolated enum MortiseResources {
  public static let zmx = Bundle.module.url(forResource: "zmx", withExtension: nil)

  public static let ghostty = Bundle.module.url(forResource: "ghostty", withExtension: nil)

  // Ghostty finds its themes, shell integration and terminfo (beside this folder) only through this variable.
  public static func exportGhosttyResourcesDirectory() {
    guard let ghostty else { return }

    setenv("GHOSTTY_RESOURCES_DIR", ghostty.path(percentEncoded: false), 1)
  }
}
