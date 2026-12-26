import Foundation

public nonisolated enum AgentSessionCommand: Equatable, Sendable {
  case message(String, images: [AgentImage] = [])
  case stopTurn
  case takeBackMessage
  case answerPermission(requestID: String, AgentPermissionAnswer)
  case answerQuestion(requestID: String, AgentQuestionAnswer)
  case answerPlan(requestID: String, AgentPlanAnswer)
  case setModel(String)
  case setEffort(String)
  case setPermissionMode(String)
  case rename(String)
  case readUsage
  case turnOnRemoteControl(name: String?)
  case turnOffRemoteControl
  case endSession
}

public nonisolated struct AgentImage: Equatable, Sendable {
  public var mediaType: String
  public var data: Data

  public init(mediaType: String, data: Data) {
    self.mediaType = mediaType
    self.data = data
  }
}

public nonisolated enum AgentPermissionAnswer: Equatable, Sendable {
  case allowOnce
  case allowAlways
  case deny
}

public nonisolated enum AgentQuestionAnswer: Equatable, Sendable {
  case answered(optionLabelsByQuestion: [String: [String]], note: String? = nil)
  case declined
  case refused(reason: String)
}

public nonisolated enum AgentPlanAnswer: Equatable, Sendable {
  case approved
  case revise(note: String)
  case rejected
}
