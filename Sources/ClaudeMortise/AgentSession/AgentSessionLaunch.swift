import Foundation

public nonisolated struct AgentSessionLaunch: Equatable, Sendable {
  public enum Conversation: Equatable, Sendable {
    case new(id: UUID)
    case resumed(idOrName: String)
  }

  public var workingDirectory: URL
  public var configDirectory: URL?
  public var conversation: Conversation
  public var name: String?
  public var model: String?
  public var effort: String?
  public var permissionMode: String?
  public var extraEnvironment: [String: String]
  public var toolDirectory: URL?
  public var extraArguments: [String]
  public var sessionFolder: URL?
  public var replyTool: AgentReplyTool?
  public var questionToolName: String?
  public var toolsReportedWithTheirInput: Set<String>

  public init(
    workingDirectory: URL,
    configDirectory: URL? = nil,
    conversation: Conversation = .new(id: UUID()),
    name: String? = nil,
    model: String? = nil,
    effort: String? = nil,
    permissionMode: String? = nil,
    extraEnvironment: [String: String] = [:],
    toolDirectory: URL? = nil,
    extraArguments: [String] = [],
    sessionFolder: URL? = nil,
    replyTool: AgentReplyTool? = nil,
    questionToolName: String? = nil,
    toolsReportedWithTheirInput: Set<String> = []
  ) {
    self.workingDirectory = workingDirectory
    self.configDirectory = configDirectory
    self.conversation = conversation
    self.name = name
    self.model = model
    self.effort = effort
    self.permissionMode = permissionMode
    self.extraEnvironment = extraEnvironment
    self.toolDirectory = toolDirectory
    self.extraArguments = extraArguments
    self.sessionFolder = sessionFolder
    self.replyTool = replyTool
    self.questionToolName = questionToolName
    self.toolsReportedWithTheirInput = toolsReportedWithTheirInput
  }
}

public nonisolated struct AgentReplyTool: Equatable, Sendable {
  public var name: String
  public var textArgument: String

  public init(name: String, textArgument: String) {
    self.name = name
    self.textArgument = textArgument
  }
}
