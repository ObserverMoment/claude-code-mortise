public nonisolated enum TerminalFontSize {
  // Monospaced terminal text looks about a point larger than an app's interface text at the same size.
  static let pointsBelowAppText = 1.0

  public static func points(matchingAppText appTextPoints: Double) -> Double {
    appTextPoints - pointsBelowAppText
  }
}
