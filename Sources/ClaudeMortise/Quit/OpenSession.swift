public nonisolated struct OpenSession: Equatable, Sendable {
  public var name: String
  public var status: ClaudeStatus?

  public init(name: String, status: ClaudeStatus?) {
    self.name = name
    self.status = status
  }
}
