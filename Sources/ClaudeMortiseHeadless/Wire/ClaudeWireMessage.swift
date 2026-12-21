import ClaudeMortise
import Foundation

nonisolated private let wireLogger = MortiseLogger("HeadlessWire")

nonisolated enum ClaudeWireMessage: Equatable, Sendable {
  struct Ask: Equatable, Sendable {
    var requestID: String
    var toolName: String
    var toolCallID: String?
    var input: WireJSON
    var suggestions: [WireJSON]
  }

  enum ContentBlock: Equatable, Sendable {
    case text(String)
    case toolUse(id: String, name: String, input: WireJSON)
  }

  struct Assistant: Equatable, Sendable {
    var messageID: String
    var blocks: [ContentBlock]
    var subagentID: String?
    var isAPIError: Bool
  }

  struct ToolResult: Equatable, Sendable {
    var callID: String
    var isError: Bool
  }

  struct TurnResult: Equatable, Sendable {
    var isError: Bool
    var terminalReason: String?
    var text: String?
  }

  case reply(WireJSON)
  case ask(Ask)
  case askWithdrawn(requestID: String)
  case sessionState(String)
  case permissionMode(String)
  case title(String)
  case turnOpened(model: String)
  case textDelta(messageID: String, blockIndex: Int, text: String)
  case assistant(Assistant)
  case toolResults([ToolResult])
  case turnResult(TurnResult)
  case usageLimits([AgentUsageLimit])
}

nonisolated extension ClaudeWireMessage {
  static func parse(line: String) -> ClaudeWireMessage? {
    guard let json = WireJSON.parse(line: line), let type = json["type"]?.string else { return nil }

    switch type {
    case "control_response": return json["response"]?["response"].map(controlReply)
    case "control_request": return ask(in: json)
    case "control_cancel_request": return json["request_id"]?.string.map(ClaudeWireMessage.askWithdrawn)
    case "system": return systemMessage(in: json)
    case "stream_event": return textDelta(in: json)
    case "assistant": return assistant(in: json)
    case "user": return toolResults(in: json)
    case "result": return turnResult(in: json)
    case "rate_limit_event": return usageLimitReached(in: json)
    default: return nil
    }
  }

  private static func ask(in json: WireJSON) -> ClaudeWireMessage? {
    guard let requestID = json["request_id"]?.string,
      let request = json["request"],
      request["subtype"]?.string == "can_use_tool",
      let toolName = request["tool_name"]?.string
    else {
      wireLogger.warning("Claude Code sent a request with no answer here: \(json["request"]?.encodedLine ?? "")")
      return nil
    }

    return .ask(
      Ask(
        requestID: requestID,
        toolName: toolName,
        toolCallID: request["tool_use_id"]?.string,
        input: request["input"] ?? [:],
        suggestions: request["permission_suggestions"]?.array ?? []
      )
    )
  }

  private static func systemMessage(in json: WireJSON) -> ClaudeWireMessage? {
    switch json["subtype"]?.string {
    case "init": json["model"]?.string.map(ClaudeWireMessage.turnOpened)
    case "session_state_changed": json["state"]?.string.map(ClaudeWireMessage.sessionState)
    case "status": json["permissionMode"]?.string.map(ClaudeWireMessage.permissionMode)
    case "session_title_changed": json["title"]?.string.map(ClaudeWireMessage.title)
    default: nil
    }
  }

  private static func textDelta(in json: WireJSON) -> ClaudeWireMessage? {
    guard json["parent_tool_use_id"]?.string == nil,
      let event = json["event"],
      event["type"]?.string == "content_block_delta",
      event["delta"]?["type"]?.string == "text_delta",
      let messageID = json["api_message_id"]?.string,
      let blockIndex = event["index"]?.number,
      let text = event["delta"]?["text"]?.string
    else { return nil }

    return .textDelta(messageID: messageID, blockIndex: Int(blockIndex), text: text)
  }

  private static func assistant(in json: WireJSON) -> ClaudeWireMessage? {
    guard let message = json["message"], let messageID = message["id"]?.string else { return nil }

    return .assistant(
      Assistant(
        messageID: messageID,
        blocks: (message["content"]?.array ?? []).compactMap(contentBlock),
        subagentID: json["agent_id"]?.string,
        isAPIError: json["is_api_error_message"]?.bool == true
      )
    )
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
    let results = (json["message"]?["content"]?.array ?? []).compactMap { block -> ToolResult? in
      guard block["type"]?.string == "tool_result", let callID = block["tool_use_id"]?.string else { return nil }

      return ToolResult(callID: callID, isError: block["is_error"]?.bool == true)
    }

    return results.isEmpty ? nil : .toolResults(results)
  }

  private static func turnResult(in json: WireJSON) -> ClaudeWireMessage {
    .turnResult(
      TurnResult(
        isError: json["is_error"]?.bool == true,
        terminalReason: json["terminal_reason"]?.string,
        text: json["result"]?.string
      )
    )
  }

  private static func controlReply(_ reply: WireJSON) -> ClaudeWireMessage {
    guard reply["rate_limits_available"] != nil else { return .reply(reply) }

    return .usageLimits(usageLimits(in: reply["rate_limits"]?.members ?? [:]))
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

  private static func usageLimitReached(in json: WireJSON) -> ClaudeWireMessage? {
    guard let limit = json["rate_limit_info"], let window = limit["rateLimitType"]?.string else { return nil }

    return .usageLimits([
      AgentUsageLimit(window: window, resetsAt: limit["resetsAt"]?.number.map(Date.init(timeIntervalSince1970:)))
    ])
  }
}
