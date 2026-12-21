import ClaudeMortise
import Foundation
import Testing

@testable import ClaudeMortiseHeadless

struct ClaudeWireMessageTests {
  @Test func aUsageLimitLineCarriesItsWindowAndResetTime() {
    let line =
      #"{"type":"rate_limit_event","rate_limit_info":"#
      + #"{"status":"allowed","rateLimitType":"five_hour","resetsAt":1797856000}}"#

    #expect(
      ClaudeWireMessage.parse(line: line)
        == .usageLimits([AgentUsageLimit(window: "five_hour", resetsAt: Date(timeIntervalSince1970: 1_797_856_000))])
    )
  }

  @Test func aUsageReplyCarriesEachWindowWithAFigure() {
    let line =
      #"{"type":"control_response","response":{"subtype":"success","request_id":"mortise-3","response":"#
      + #"{"subscription_type":"max","rate_limits_available":true,"rate_limits":{"#
      + #""seven_day":{"utilization":41,"resets_at":"2026-12-10T09:00:00+00:00"},"#
      + #""five_hour":{"utilization":23,"utilization_precise":23.4,"resets_at":"2026-12-05T15:40:00.943648+00:00"},"#
      + #""seven_day_sonnet":{"utilization":null,"resets_at":null},"seven_day_opus":null}}}}"#

    #expect(
      ClaudeWireMessage.parse(line: line)
        == .usageLimits([
          AgentUsageLimit(
            window: "five_hour", percentUsed: 23.4, resetsAt: Date(timeIntervalSince1970: 1_796_485_200)
          ),
          AgentUsageLimit(window: "seven_day", percentUsed: 41, resetsAt: Date(timeIntervalSince1970: 1_796_893_200)),
        ])
    )
  }

  @Test func aStartUpReplyNamesTheSignedInAccount() {
    let line =
      #"{"type":"control_response","response":{"subtype":"success","request_id":"mortise-1","response":"#
      + #"{"commands":[],"models":[],"current_permission_mode":"plan","#
      + #""account":{"email":"dev@example.com","organization":"Example","subscriptionType":"team"}}}}"#

    #expect(
      ClaudeWireMessage.parse(line: line)
        == .sessionStarted(
          AgentSessionStart(
            permissionMode: "plan",
            account: AgentAccount(email: "dev@example.com", organization: "Example", plan: "team")
          )
        )
    )
  }

  @Test func aFailedTurnWithNoResultTextCarriesItsErrors() {
    let line =
      #"{"type":"result","subtype":"error_max_turns","is_error":true,"terminal_reason":"max_turns","#
      + #""errors":["Reached the turn limit.","Stopped."]}"#

    #expect(
      ClaudeWireMessage.parse(line: line)
        == .turnResult(
          ClaudeWireMessage.TurnResult(
            isError: true, terminalReason: "max_turns", text: "Reached the turn limit.\nStopped."
          )
        )
    )
  }

  @Test func aRequestThatIsNotAToolAskIsMarkedUnsupported() {
    let line = #"{"type":"control_request","request_id":"req-9","request":{"subtype":"elicitation"}}"#

    #expect(ClaudeWireMessage.parse(line: line) == .unsupportedRequest(requestID: "req-9"))
  }

  @Test func aSubAgentsStreamedTextIsLeftOut() {
    let line =
      #"{"type":"stream_event","api_message_id":"msg_1","parent_tool_use_id":"toolu_1","event":"#
      + #"{"type":"content_block_delta","index":0,"delta":{"type":"text_delta","text":"inner"}}}"#

    #expect(ClaudeWireMessage.parse(line: line) == nil)
  }

  @Test func aLineSeparatorInsideAStringSurvives() {
    let text = "a\u{2028}b"
    let line = #"{"type":"assistant","message":{"id":"msg_1","content":[{"type":"text","text":""# + text + #""}]}}"#

    #expect(
      ClaudeWireMessage.parse(line: line)
        == .assistant(
          ClaudeWireMessage.Assistant(messageID: "msg_1", blocks: [.text(text)], subagentID: nil, isAPIError: false)
        )
    )
  }

  @Test func aToolAskWithNoToolNameIsMarkedUnsupported() {
    let line = #"{"type":"control_request","request_id":"req-9","request":{"subtype":"can_use_tool","input":{}}}"#

    #expect(ClaudeWireMessage.parse(line: line) == .unsupportedRequest(requestID: "req-9"))
  }

  @Test func aTextDeltaWithAnImpossibleBlockIndexIsSkipped() {
    let line =
      #"{"type":"stream_event","api_message_id":"msg_1","parent_tool_use_id":null,"event":"#
      + #"{"type":"content_block_delta","index":1e19,"delta":{"type":"text_delta","text":"Hi"}}}"#

    #expect(ClaudeWireMessage.parse(line: line) == nil)
  }

  @Test func aFailedTurnWithOnlyADiagnosticLineFallsBackToItsKind() {
    let line =
      #"{"type":"result","subtype":"error_during_execution","is_error":true,"terminal_reason":"model_error","#
      + #""errors":["[ede_diagnostic] result_type=user last_content_type=n/a stop_reason=null"]}"#

    #expect(
      ClaudeWireMessage.parse(line: line)
        == .turnResult(
          ClaudeWireMessage.TurnResult(isError: true, terminalReason: "model_error", text: "error_during_execution")
        )
    )
  }

  @Test(arguments: [
    "", "not json", "[]", "42", "null", #"{"type":"something_new"}"#, #"{"type":"system","subtype":"something_new"}"#,
  ])
  func linesTheEngineDoesNotKnowAreSkipped(line: String) {
    #expect(ClaudeWireMessage.parse(line: line) == nil)
  }
}
