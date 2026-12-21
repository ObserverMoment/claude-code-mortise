public nonisolated struct AgentSession: Sendable {
  public var events: AsyncStream<AgentSessionEvent>
  public var send: @Sendable (AgentSessionCommand) async -> Void

  public init(
    events: AsyncStream<AgentSessionEvent>,
    send: @escaping @Sendable (AgentSessionCommand) async -> Void
  ) {
    self.events = events
    self.send = send
  }
}

extension AgentSession {
  public nonisolated static func ended(_ end: AgentSessionEnd) -> AgentSession {
    let events = AsyncStream<AgentSessionEvent> { continuation in
      continuation.yield(.ended(end))
      continuation.finish()
    }

    return AgentSession(events: events, send: { _ in })
  }
}
