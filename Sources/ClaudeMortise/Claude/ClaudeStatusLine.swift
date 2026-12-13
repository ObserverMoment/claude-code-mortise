public nonisolated enum ClaudeStatusLine {
  // Claude Code reruns the command on its own only after a reply, so a /model or /effort change waits for this tick.
  public static let refreshIntervalSeconds = 2

  public static func command(whenSet tabVariable: String) -> String {
    ClaudeHookCommand.statusLine(whenSet: tabVariable)
  }
}
