public nonisolated enum ClaudeStatus: String, Equatable, Sendable {
  case busy
  case needsInput
  case idle

  public static func after(_ event: HookEvent, was previousStatus: ClaudeStatus?) -> ClaudeStatus? {
    switch event {
    case .sessionStart, .error: .idle
    case .busy, .promptSubmitted, .compacting: .busy
    case .awaitingInput: .needsInput
    // Claude Mortise's SessionEnd hook sends idle after session_end, which must not show an ended Claude as idle.
    case .idle, .background: previousStatus == nil ? nil : .idle
    case .sessionEnd: nil
    case .status: previousStatus
    }
  }
}

nonisolated extension HookEvent {
  public init?(claudeContextID: String, metadata: String) {
    guard claudeContextID == AgentPresenceOSC.agentID,
      let presence = AgentPresenceOSC.parse(id: claudeContextID, metadata: metadata)
    else { return nil }

    self.init(rawValue: presence.eventRawValue)
  }
}
