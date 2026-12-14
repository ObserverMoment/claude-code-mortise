import Foundation

public nonisolated enum OuterSession {
  public static func variableNames(in environment: [String: String]) -> Set<String> {
    Set(environment.keys.filter { isVariable($0, in: environment) })
  }

  // An app started from inside zmx or Claude Code must not hand that session to its own terminal.
  public static func isVariable(_ name: String, in environment: [String: String]) -> Bool {
    if name == "ZMX_SESSION" { return true }
    guard environment["CLAUDECODE"] != nil else { return false }

    return name == "CLAUDECODE" || name.hasPrefix("CLAUDE_") || name.hasPrefix("ANTHROPIC_")
  }
}
