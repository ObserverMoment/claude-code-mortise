public nonisolated struct TerminalProgressReport: Equatable, Sendable {
  public enum State: Equatable, Sendable {
    case remove
    case set
    case error
    case indeterminate
    case pause
  }

  public let state: State
  public let value: Int?

  public init(state: State, value: Int? = nil) {
    self.state = state
    self.value = value
  }

  static let conEmuProgressPrefix = "4;"

  // Mirrors Ghostty 1.4.0's OSC 9;4 parser so a tab reads progress exactly as Ghostty would.
  public init?(osc9Payload payload: String) {
    guard payload.hasPrefix(Self.conEmuProgressPrefix) else { return nil }

    let afterPrefix = payload.dropFirst(Self.conEmuProgressPrefix.count)
    guard let code = afterPrefix.first else { return nil }

    let afterCode = afterPrefix.dropFirst()
    switch code {
    case "0": self.init(state: .remove)
    case "1": self.init(state: .set, value: Self.percent(afterCode, whenAbsent: 0))
    case "2": self.init(state: .error, value: Self.percent(afterCode, whenAbsent: nil))
    case "3": self.init(state: .indeterminate)
    case "4": self.init(state: .pause, value: Self.percent(afterCode, whenAbsent: nil))
    default: return nil
    }
  }

  private static func percent(_ afterCode: Substring, whenAbsent fallback: Int?) -> Int? {
    guard afterCode.first == ";" else { return fallback }
    guard let value = UInt(afterCode.dropFirst()) else { return nil }

    return Int(min(value, 100))
  }
}
