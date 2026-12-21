public nonisolated enum AgentSessionCommand: Equatable, Sendable {
  case message(String)
  case stopTurn
  case answerPermission(requestID: String, AgentPermissionAnswer)
  case answerQuestion(requestID: String, AgentQuestionAnswer)
  case answerPlan(requestID: String, AgentPlanAnswer)
  case setModel(String)
  case setEffort(String)
  case setPermissionMode(String)
  case rename(String)
  case readUsage
  case endSession
}

public nonisolated enum AgentPermissionAnswer: Equatable, Sendable {
  case allowOnce
  case allowAlways
  case deny
}

public nonisolated enum AgentQuestionAnswer: Equatable, Sendable {
  case answered(optionLabelsByQuestion: [String: [String]])
  case declined
}

public nonisolated enum AgentPlanAnswer: Equatable, Sendable {
  case approved
  case revise(note: String)
  case rejected
}
