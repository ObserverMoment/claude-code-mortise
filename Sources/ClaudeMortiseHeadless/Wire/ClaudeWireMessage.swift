import ClaudeMortise
import Foundation

nonisolated private let wireLogger = MortiseLogger("HeadlessWire")

nonisolated enum ClaudeWireMessage: Equatable, Sendable {
  struct Ask: Equatable, Sendable {
    enum Kind: Equatable, Sendable {
      case permission
      case question
      case plan
    }

    var requestID: String
    var toolName: String
    var toolCallID: String?
    var subagentID: String?
    var input: WireJSON
    var suggestions: [WireJSON]

    var kindByClaudesOwnTools: Kind {
      switch toolName {
      case AgentPresenceOSC.questionToolName: .question
      case AgentPresenceOSC.planToolName: .plan
      default: .permission
      }
    }

    var suggestionsThatAlwaysAllow: [WireJSON] {
      suggestions.filter { $0["type"]?.string == "addRules" && $0["behavior"]?.string == "allow" }
    }
  }

  enum ContentBlock: Equatable, Sendable {
    case text(String)
    case toolUse(id: String, name: String, input: WireJSON)
  }

  enum APIError: Equatable, Sendable {
    case signInRefused
    case other
  }

  struct Assistant: Equatable, Sendable {
    var messageID: String
    var blocks: [ContentBlock]
    var subagentID: String?
    var apiError: APIError?
  }

  struct ToolResult: Equatable, Sendable {
    var callID: String
    var isError: Bool
    var structuredResult: WireJSON?
  }

  enum MessageStep: String, Equatable, Sendable {
    case received = "queued"
    case takenUp = "started"
    case completed
    case cancelled
  }

  struct TurnResult: Equatable, Sendable {
    var isError: Bool
    var terminalReason: String?
    var text: String?
  }

  case sessionStarted(AgentSessionStart)
  case settingsApplied(model: String?, effort: String?, reasonRemoteControlIsNotAllowed: String? = nil)
  case modelSet(String)
  case ask(Ask)
  case askWithdrawn(requestID: String)
  case unsupportedRequest(requestID: String)
  case sessionState(String)
  case permissionMode(String)
  case permissionModeSet(String, requestID: String)
  case requestDone(requestID: String)
  case requestRefused(requestID: String, reason: String?)
  case remoteControlTurnedOn(URL)
  case remoteControlFailed(reason: String)
  case title(String)
  case turnOpened(model: String, conversationID: String?)
  case conversationCompacted
  case conversationCleared
  case messageStepped(messageID: String, MessageStep)
  case textDelta(messageID: String, blockIndex: Int, text: String)
  case assistant(Assistant)
  case toolResults([ToolResult])
  case subagentStarted(AgentSubagent)
  case taskEnded(id: String)
  case backgroundTasksChanged(isWorkRunning: Bool)
  case turnResult(TurnResult)
  case usageLimits([AgentUsageLimit])
}

nonisolated extension ClaudeWireMessage {
  static func parse(line: String) -> ClaudeWireMessage? {
    guard let json = WireJSON.parse(line: line), let type = json["type"]?.string else { return nil }

    switch type {
    case "control_response": return controlResponse(in: json)
    case "control_request": return ask(in: json)
    case "control_cancel_request": return json["request_id"]?.string.map(ClaudeWireMessage.askWithdrawn)
    case "system": return systemMessage(in: json)
    case "stream_event": return textDelta(in: json)
    case "assistant": return assistant(in: json)
    case "user": return toolResults(in: json)
    case "result": return turnResult(in: json)
    case "rate_limit_event": return usageWindowNotice(in: json)
    case "command_lifecycle": return messageStep(in: json)
    case "conversation_reset": return .conversationCleared
    default: return nil
    }
  }

  private static func ask(in json: WireJSON) -> ClaudeWireMessage? {
    guard let requestID = json["request_id"]?.string, let request = json["request"] else { return nil }

    guard request["subtype"]?.string == "can_use_tool", let toolName = request["tool_name"]?.string else {
      wireLogger.warning("Claude Code sent a request this engine refuses: \(request["subtype"]?.string ?? "")")
      return .unsupportedRequest(requestID: requestID)
    }

    return .ask(
      Ask(
        requestID: requestID,
        toolName: toolName,
        toolCallID: request["tool_use_id"]?.string,
        subagentID: request["agent_id"]?.string,
        input: request["input"] ?? [:],
        suggestions: request["permission_suggestions"]?.array ?? []
      )
    )
  }

  private static func messageStep(in json: WireJSON) -> ClaudeWireMessage? {
    guard let messageID = json["command_uuid"]?.string, let step = json["state"]?.string.flatMap(MessageStep.init)
    else { return nil }

    return .messageStepped(messageID: messageID, step)
  }

  private static func systemMessage(in json: WireJSON) -> ClaudeWireMessage? {
    switch json["subtype"]?.string {
    case "init": json["model"]?.string.map { .turnOpened(model: $0, conversationID: json["session_id"]?.string) }
    case "compact_boundary": .conversationCompacted
    case "session_state_changed": json["state"]?.string.map(ClaudeWireMessage.sessionState)
    case "status": json["permissionMode"]?.string.map(ClaudeWireMessage.permissionMode)
    case "session_title_changed": json["title"]?.string.map(ClaudeWireMessage.title)
    case "task_started": subagentStarted(in: json)
    case "task_notification": json["task_id"]?.string.map(ClaudeWireMessage.taskEnded)
    case "background_tasks_changed": backgroundTasksChanged(in: json)
    case "bridge_state": remoteControlFailure(in: json)
    default: nil
    }
  }

  // Remote Control's connection is called a bridge on the wire, and its other states only follow one that is on.
  private static func remoteControlFailure(in json: WireJSON) -> ClaudeWireMessage? {
    guard json["state"]?.string == "failed" else { return nil }

    return .remoteControlFailed(reason: json["detail"]?.string ?? "")
  }

  private static let subagentTaskType = "local_agent"

  private static func subagentStarted(in json: WireJSON) -> ClaudeWireMessage? {
    guard json["task_type"]?.string == subagentTaskType, let id = json["task_id"]?.string else { return nil }

    return .subagentStarted(AgentSubagent(id: id, type: json["subagent_type"]?.string))
  }

  // Claude Code marks a task as ambient when it is no activity, such as its own housekeeping, and asks not to show it.
  private static func backgroundTasksChanged(in json: WireJSON) -> ClaudeWireMessage? {
    json["tasks"]?.array.map { tasks in
      .backgroundTasksChanged(isWorkRunning: tasks.contains { $0["ambient"]?.bool != true })
    }
  }

  private static func textDelta(in json: WireJSON) -> ClaudeWireMessage? {
    guard json["parent_tool_use_id"]?.string == nil,
      let event = json["event"],
      event["type"]?.string == "content_block_delta",
      event["delta"]?["type"]?.string == "text_delta",
      let messageID = json["api_message_id"]?.string,
      let blockIndex = event["index"]?.number.flatMap(Int.init(exactly:)),
      let text = event["delta"]?["text"]?.string
    else { return nil }

    return .textDelta(messageID: messageID, blockIndex: blockIndex, text: text)
  }

  private static func assistant(in json: WireJSON) -> ClaudeWireMessage? {
    guard let message = json["message"], let messageID = message["id"]?.string else { return nil }

    return .assistant(
      Assistant(
        messageID: messageID,
        blocks: (message["content"]?.array ?? []).compactMap(contentBlock),
        subagentID: json["agent_id"]?.string,
        apiError: apiError(in: json)
      )
    )
  }

  private static let signInRefusal = "authentication_failed"

  private static func apiError(in json: WireJSON) -> APIError? {
    guard json["is_api_error_message"]?.bool == true else { return nil }

    return json["error"]?.string == signInRefusal ? .signInRefused : .other
  }

  private static func contentBlock(_ block: WireJSON) -> ContentBlock? {
    switch block["type"]?.string {
    case "text":
      return block["text"]?.string.map(ContentBlock.text)
    case "tool_use":
      guard let id = block["id"]?.string, let name = block["name"]?.string else { return nil }

      return .toolUse(id: id, name: name, input: block["input"] ?? [:])
    default:
      return nil
    }
  }

  private static func toolResults(in json: WireJSON) -> ClaudeWireMessage? {
    var results = (json["message"]?["content"]?.array ?? []).compactMap { block -> ToolResult? in
      guard block["type"]?.string == "tool_result", let callID = block["tool_use_id"]?.string else { return nil }

      return ToolResult(callID: callID, isError: block["is_error"]?.bool == true)
    }

    // A line carries one report, so it can only be matched to a call when the line holds one result.
    if results.count == 1 {
      results[0].structuredResult = json["tool_use_result"]
    }

    return results.isEmpty ? nil : .toolResults(results)
  }

  private static func turnResult(in json: WireJSON) -> ClaudeWireMessage {
    .turnResult(
      TurnResult(
        isError: json["is_error"]?.bool == true,
        terminalReason: json["terminal_reason"]?.string,
        text: json["result"]?.string ?? errorText(in: json)
      )
    )
  }

  private static let diagnosticErrorPrefix = "[ede_diagnostic]"

  private static func errorText(in result: WireJSON) -> String? {
    let errors = (result["errors"]?.array ?? []).compactMap(\.string)
      .filter { !$0.hasPrefix(diagnosticErrorPrefix) }

    return errors.isEmpty ? result["subtype"]?.string : errors.joined(separator: "\n")
  }

  private static func controlResponse(in json: WireJSON) -> ClaudeWireMessage? {
    guard let response = json["response"] else { return nil }

    let requestID = response["request_id"]?.string
    if response["subtype"]?.string == "error" {
      return requestID.map { .requestRefused(requestID: $0, reason: response["error"]?.string) }
    }

    guard let reply = response["response"] else { return requestID.map(ClaudeWireMessage.requestDone) }

    return controlReply(reply, to: requestID)
  }

  private static func controlReply(_ reply: WireJSON, to requestID: String?) -> ClaudeWireMessage? {
    if reply["commands"] != nil {
      return .sessionStarted(sessionStart(in: reply))
    }

    if reply["rate_limits_available"] != nil {
      return .usageLimits(usageLimits(in: reply["rate_limits"]?.members ?? [:]))
    }

    if let applied = reply["applied"] {
      return .settingsApplied(
        model: applied["model"]?.string, effort: applied["effort"]?.string,
        reasonRemoteControlIsNotAllowed: reply["remote_control_policy_lock_reason"]?.string)
    }

    if let address = reply["session_url"]?.string.flatMap(URL.init(string:)) {
      return .remoteControlTurnedOn(address)
    }

    if let mode = reply["mode"]?.string, let requestID {
      return .permissionModeSet(mode, requestID: requestID)
    }

    if let model = reply["model"]?.string {
      return .modelSet(model)
    }

    return requestID.map(ClaudeWireMessage.requestDone)
  }

  private static func sessionStart(in reply: WireJSON) -> AgentSessionStart {
    AgentSessionStart(
      permissionMode: reply["current_permission_mode"]?.string,
      account: AgentAccount(
        email: reply["account"]?["email"]?.string,
        organization: reply["account"]?["organization"]?.string,
        plan: reply["account"]?["subscriptionType"]?.string
      ),
      models: (reply["models"]?.array ?? []).compactMap(modelChoice),
      commands: (reply["commands"]?.array ?? []).compactMap(commandChoice)
    )
  }

  private static func modelChoice(_ model: WireJSON) -> AgentModelChoice? {
    guard let id = model["value"]?.string else { return nil }

    return AgentModelChoice(
      id: id,
      resolvedID: model["resolvedModel"]?.string,
      name: model["displayName"]?.string ?? id,
      effortLevels: (model["supportedEffortLevels"]?.array ?? []).compactMap(\.string)
    )
  }

  private static func commandChoice(_ command: WireJSON) -> AgentCommandChoice? {
    guard let name = command["name"]?.string else { return nil }

    return AgentCommandChoice(
      name: name,
      summary: command["description"]?.string ?? "",
      argumentHint: command["argumentHint"]?.string
    )
  }

  private static func usageLimits(in windows: [String: WireJSON]) -> [AgentUsageLimit] {
    windows.sorted { $0.key < $1.key }.compactMap { window, limit in
      guard let percentUsed = limit["utilization_precise"]?.number ?? limit["utilization"]?.number else { return nil }

      return AgentUsageLimit(
        window: window,
        percentUsed: percentUsed,
        resetsAt: limit["resets_at"]?.string.flatMap(date(fromISO8601:))
      )
    }
  }

  private static func date(fromISO8601 text: String) -> Date? {
    try? Date(text.replacing(/\.\d+/, with: ""), strategy: .iso8601)
  }

  private static func usageWindowNotice(in json: WireJSON) -> ClaudeWireMessage? {
    guard let limit = json["rate_limit_info"], let window = limit["rateLimitType"]?.string else { return nil }

    return .usageLimits([
      AgentUsageLimit(window: window, resetsAt: limit["resetsAt"]?.number.map(Date.init(timeIntervalSince1970:)))
    ])
  }
}
