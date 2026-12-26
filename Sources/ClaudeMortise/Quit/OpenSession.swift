public nonisolated struct OpenSession: Equatable, Sendable {
  public var name: String
  public var status: ClaudeStatus?

  public init(name: String, status: ClaudeStatus?) {
    self.name = name
    self.status = status
  }
}

nonisolated extension ClaudeStatus {
  public var label: String {
    switch self {
    case .busy: "Working"
    case .needsInput: "Needs input"
    case .idle: "Idle"
    }
  }
}
