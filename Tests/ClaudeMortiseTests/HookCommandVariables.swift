enum ManagedHookCommandVariables {
  nonisolated(unsafe) private static let pattern = #/\$(\{)?([A-Za-z_][A-Za-z0-9_]*)([:\-+=?#%\/])?/#

  static func names(in command: String) -> Set<String> {
    Set(
      command.matches(of: pattern)
        .filter { $0.1 == nil || $0.3 == nil }
        .map { String($0.2) }
    )
  }

  static func unexpected(in command: String) -> Set<String> {
    names(in: command).filter { !$0.hasPrefix("__") }
  }
}
