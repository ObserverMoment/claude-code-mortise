import Foundation

public nonisolated enum AgentSessionEvent: Equatable, Sendable {
  case started(AgentSessionStart)
  case statusChanged(ClaudeStatus)
  case messageReceived(String)
  case messageTakenUp(String, opensTurn: Bool)
  case messageFromElsewhereReceived(id: String)
  case messageFromElsewhereTakenUp(id: String, opensTurn: Bool)
  case messageFromElsewhereCancelled(id: String)
  case replyText(AgentReplyText)
  case toolStarted(AgentToolCall)
  case toolEnded(callID: String, succeeded: Bool)
  case toDoChanged(reportJSON: String)
  case subagentStarted(AgentSubagent)
  case subagentEnded(id: String)
  case backgroundWorkChanged(isRunning: Bool)
  case permissionRequested(AgentPermissionRequest)
  case questionAsked(AgentQuestionRequest)
  case planProposed(AgentPlanProposal)
  case requestWithdrawn(requestID: String)
  case turnEnded(AgentTurnOutcome)
  case modelChanged(String)
  case effortChanged(String)
  case permissionModeChanged(String)
  case permissionModeRefused(String)
  case renamed(String)
  case conversationCompacted
  case conversationStartedAfresh(id: String)
  case usageChanged(AgentUsageLimit)
  case remoteControlChanged(AgentRemoteControl)
  case ended(AgentSessionEnd)
}

public nonisolated struct AgentSessionStart: Equatable, Sendable {
  public var permissionMode: String?
  public var account: AgentAccount
  public var models: [AgentModelChoice]
  public var commands: [AgentCommandChoice]

  public init(
    permissionMode: String? = nil,
    account: AgentAccount = AgentAccount(),
    models: [AgentModelChoice] = [],
    commands: [AgentCommandChoice] = []
  ) {
    self.permissionMode = permissionMode
    self.account = account
    self.models = models
    self.commands = commands
  }
}

public nonisolated struct AgentAccount: Equatable, Sendable {
  public var email: String?
  public var organization: String?
  public var plan: String?

  public init(email: String? = nil, organization: String? = nil, plan: String? = nil) {
    self.email = email
    self.organization = organization
    self.plan = plan
  }
}

public nonisolated struct AgentModelChoice: Equatable, Sendable, Identifiable {
  public var id: String
  public var resolvedID: String?
  public var name: String
  public var effortLevels: [String]

  public init(id: String, resolvedID: String? = nil, name: String, effortLevels: [String]) {
    self.id = id
    self.resolvedID = resolvedID
    self.name = name
    self.effortLevels = effortLevels
  }
}

public nonisolated struct AgentCommandChoice: Equatable, Sendable {
  public var name: String
  public var summary: String
  public var argumentHint: String?

  public init(name: String, summary: String, argumentHint: String? = nil) {
    self.name = name
    self.summary = summary
    self.argumentHint = argumentHint
  }
}

public nonisolated struct AgentReplyText: Equatable, Sendable, Identifiable {
  public var id: String
  public var text: String
  public var isComplete: Bool

  public init(id: String, text: String, isComplete: Bool) {
    self.id = id
    self.text = text
    self.isComplete = isComplete
  }
}

public nonisolated struct AgentToolCall: Equatable, Sendable, Identifiable {
  public var id: String
  public var name: String
  public var detail: String?
  public var subagentID: String?
  public var inputJSON: String?

  public init(
    id: String,
    name: String,
    detail: String? = nil,
    subagentID: String? = nil,
    inputJSON: String? = nil
  ) {
    self.id = id
    self.name = name
    self.detail = detail
    self.subagentID = subagentID
    self.inputJSON = inputJSON
  }
}

public nonisolated struct AgentSubagent: Equatable, Sendable, Identifiable {
  public var id: String
  public var type: String?

  public init(id: String, type: String? = nil) {
    self.id = id
    self.type = type
  }
}

public nonisolated struct AgentPermissionRequest: Equatable, Sendable, Identifiable {
  public var id: String
  public var toolCallID: String?
  public var toolName: String
  public var detail: String?
  public var alwaysAllowRules: [String]

  public init(
    id: String, toolCallID: String? = nil, toolName: String, detail: String? = nil, alwaysAllowRules: [String] = []
  ) {
    self.id = id
    self.toolCallID = toolCallID
    self.toolName = toolName
    self.detail = detail
    self.alwaysAllowRules = alwaysAllowRules
  }
}

public nonisolated struct AgentQuestionRequest: Equatable, Sendable, Identifiable {
  public var id: String
  public var questions: [AgentQuestion]
  public var toolName: String
  public var subagentID: String?
  public var inputJSON: String

  public init(
    id: String,
    questions: [AgentQuestion],
    toolName: String = AgentPresenceOSC.questionToolName,
    subagentID: String? = nil,
    inputJSON: String = "{}"
  ) {
    self.id = id
    self.questions = questions
    self.toolName = toolName
    self.subagentID = subagentID
    self.inputJSON = inputJSON
  }
}

public nonisolated struct AgentQuestion: Equatable, Sendable {
  public var question: String
  public var header: String
  public var options: [AgentQuestionOption]
  public var allowsSeveral: Bool

  public init(question: String, header: String, options: [AgentQuestionOption], allowsSeveral: Bool) {
    self.question = question
    self.header = header
    self.options = options
    self.allowsSeveral = allowsSeveral
  }
}

public nonisolated struct AgentQuestionOption: Equatable, Sendable {
  public var label: String
  public var detail: String

  public init(label: String, detail: String) {
    self.label = label
    self.detail = detail
  }
}

public nonisolated struct AgentPlanProposal: Equatable, Sendable, Identifiable {
  public var id: String
  public var plan: String

  public init(id: String, plan: String) {
    self.id = id
    self.plan = plan
  }
}

public nonisolated enum AgentTurnOutcome: Equatable, Sendable {
  case completed
  case stopped
  case failed(message: String)
  case signInRefused(message: String)
}

public nonisolated struct AgentUsageLimit: Equatable, Sendable {
  public var window: String
  public var percentUsed: Double?
  public var resetsAt: Date?

  public init(window: String, percentUsed: Double? = nil, resetsAt: Date? = nil) {
    self.window = window
    self.percentUsed = percentUsed
    self.resetsAt = resetsAt
  }
}

public nonisolated enum AgentRemoteControl: Equatable, Sendable {
  case notAllowed(reason: String)
  case off
  case connected(URL)
  case failed(reason: String)
}

public nonisolated enum AgentSessionEnd: Equatable, Sendable {
  case exited(status: Int32)
  case failedToStart(String)
}
