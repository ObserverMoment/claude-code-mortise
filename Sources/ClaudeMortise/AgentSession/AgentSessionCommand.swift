public nonisolated enum AgentSessionCommand: Equatable, Sendable {
  case send(String)
  case stop
  case answerPermission(requestID: String, AgentPermissionAnswer)
  case answerQuestion(requestID: String, AgentQuestionAnswer)
  case answerPlan(requestID: String, AgentPlanAnswer)
  case setModel(String)
  case setEffort(String)
  case setPermissionMode(String)
  case rename(String)
  case readUsage
  case end
}

public nonisolated enum AgentPermissionAnswer: Equatable, Sendable {
  case allowOnce
  case allowAlways
  case deny
}

public nonisolated enum AgentQuestionAnswer: Equatable, Sendable {
  case answered([String: [String]])
  case declined
}

public nonisolated enum AgentPlanAnswer: Equatable, Sendable {
  case approved
  case rejected(note: String?)
}
