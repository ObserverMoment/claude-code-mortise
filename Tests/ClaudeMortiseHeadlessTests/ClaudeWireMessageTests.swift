import ClaudeMortise
import Foundation
import Testing

@testable import ClaudeMortiseHeadless

struct ClaudeWireMessageTests {
  @Test func onlyATaskThatIsASubAgentStartsOne() {
    let subagent =
      #"{"type":"system","subtype":"task_started","task_id":"a7","task_type":"local_agent","#
      + #""subagent_type":"Explore","tool_use_id":"toolu_1"}"#
    let shellCommand = #"{"type":"system","subtype":"task_started","task_id":"b3","task_type":"local_bash"}"#

    #expect(ClaudeWireMessage.parse(line: subagent) == .subagentStarted(AgentSubagent(id: "a7", type: "Explore")))
    #expect(ClaudeWireMessage.parse(line: shellCommand) == nil)
  }

  @Test(arguments: [
    (#"[]"#, false),
    (#"[{"task_id":"b3","task_type":"local_bash"}]"#, true),
    (#"[{"task_id":"m1","task_type":"dream","ambient":true}]"#, false),
    (#"[{"task_id":"m1","task_type":"dream","ambient":true},{"task_id":"b3","task_type":"local_bash"}]"#, true),
  ])
  func aBackgroundTaskIsWorkUnlessClaudeCodeMarksItAsAmbient(tasks: String, isWorkRunning: Bool) {
    let change = #"{"type":"system","subtype":"background_tasks_changed","tasks":\#(tasks)}"#

    #expect(ClaudeWireMessage.parse(line: change) == .backgroundTasksChanged(isWorkRunning: isWorkRunning))
  }

  @Test func aChangeOfBackgroundTasksWithNoListOfThemSaysNothing() {
    #expect(ClaudeWireMessage.parse(line: #"{"type":"system","subtype":"background_tasks_changed"}"#) == nil)
  }

  @Test func aTurnsOpeningLineNamesItsModelAndItsConversation() {
    let opening = #"{"type":"system","subtype":"init","model":"claude-opus-5-5","session_id":"0d676750"}"#

    #expect(
      ClaudeWireMessage.parse(line: opening) == .turnOpened(model: "claude-opus-5-5", conversationID: "0d676750"))
  }

  @Test func aCompactBoundaryIsACompactedConversation() {
    let boundary =
      #"{"type":"system","subtype":"compact_boundary","session_id":"6da82e17","#
      + #""compact_metadata":{"trigger":"manual","pre_tokens":32,"post_tokens":2524}}"#

    #expect(ClaudeWireMessage.parse(line: boundary) == .conversationCompacted)
  }

  @Test func aConversationResetIsAClearedConversation() {
    let reset = #"{"type":"conversation_reset","trigger":"clear","session_id":"6da82e17"}"#

    #expect(ClaudeWireMessage.parse(line: reset) == .conversationCleared)
  }

  @Test func aMessagesStepsNameTheMessageAndOnlyKnownStepsAreRead() {
    let started = #"{"type":"command_lifecycle","command_uuid":"message-1","state":"started"}"#
    let queued = #"{"type":"command_lifecycle","command_uuid":"message-1","state":"queued"}"#
    let unknown = #"{"type":"command_lifecycle","command_uuid":"message-1","state":"paused"}"#

    #expect(ClaudeWireMessage.parse(line: started) == .messageStepped(messageID: "message-1", .takenUp))
    #expect(ClaudeWireMessage.parse(line: queued) == .messageStepped(messageID: "message-1", .received))
    #expect(ClaudeWireMessage.parse(line: unknown) == nil)
    #expect(ClaudeWireMessage.parse(line: #"{"type":"command_lifecycle","state":"started"}"#) == nil)
  }

  @Test func aLinesReportBelongsToItsOnlyToolResult() {
    let one =
      #"{"type":"user","message":{"content":[{"type":"tool_result","tool_use_id":"toolu_1"}]},"#
      + #""tool_use_result":{"task":{"id":"1"}}}"#
    let two =
      #"{"type":"user","message":{"content":[{"type":"tool_result","tool_use_id":"toolu_1"},"#
      + #"{"type":"tool_result","tool_use_id":"toolu_2","is_error":true}]},"tool_use_result":{"task":{"id":"1"}}}"#

    #expect(
      ClaudeWireMessage.parse(line: one)
        == .toolResults([
          ClaudeWireMessage.ToolResult(callID: "toolu_1", isError: false, structuredResult: ["task": ["id": "1"]])
        ])
    )
    #expect(
      ClaudeWireMessage.parse(line: two)
        == .toolResults([
          ClaudeWireMessage.ToolResult(callID: "toolu_1", isError: false),
          ClaudeWireMessage.ToolResult(callID: "toolu_2", isError: true),
        ])
    )
  }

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

  @Test func aRefusedRequestIsNamedByItsIDAndSaysWhy() {
    let line =
      #"{"type":"control_response","response":{"subtype":"error","request_id":"mortise-3","#
      + #""error":"Cannot set permission mode","error_code":"bypass_not_launched"}}"#

    #expect(
      ClaudeWireMessage.parse(line: line)
        == .requestRefused(requestID: "mortise-3", reason: "Cannot set permission mode"))
  }

  @Test func aRequestAnsweredWithNothingToSayIsDone() {
    let line = #"{"type":"control_response","response":{"subtype":"success","request_id":"mortise-3"}}"#

    #expect(ClaudeWireMessage.parse(line: line) == .requestDone(requestID: "mortise-3"))
  }

  @Test(arguments: ["ready", "connected"])
  func aRemoteControlConnectionThatHasNotFailedSaysNothing(state: String) {
    #expect(ClaudeWireMessage.parse(line: #"{"type":"system","subtype":"bridge_state","state":"\#(state)"}"#) == nil)
  }

  @Test func aRemoteControlConnectionThatFailedSaysWhy() {
    let line =
      #"{"type":"system","subtype":"bridge_state","state":"failed","detail":"Not signed in","#
      + #""failure_kind":"terminal"}"#

    #expect(ClaudeWireMessage.parse(line: line) == .remoteControlFailed(reason: "Not signed in"))
  }

  @Test func remoteControlTurnedOnCarriesItsAddress() throws {
    let address = try #require(URL(string: "https://claude.ai/code/session_1"))
    let line =
      #"{"type":"control_response","response":{"subtype":"success","request_id":"mortise-remote-control-on-3","#
      + #""response":{"session_url":"https://claude.ai/code/session_1","keeps_session_on_exit":false}}}"#

    #expect(ClaudeWireMessage.parse(line: line) == .remoteControlTurnedOn(address))
  }

  @Test func theSettingsOfAnAccountThatIsNotAllowedRemoteControlSayWhy() {
    let line =
      #"{"type":"control_response","response":{"subtype":"success","request_id":"mortise-2","#
      + #""response":{"applied":{"model":"opus"},"remote_control_policy_lock_reason":"Disabled"}}}"#

    #expect(
      ClaudeWireMessage.parse(line: line)
        == .settingsApplied(model: "opus", effort: nil, reasonRemoteControlIsNotAllowed: "Disabled"))
  }

  @Test func aPermissionModeReplyCarriesTheModeAndTheRequestItAnswers() {
    let line =
      #"{"type":"control_response","response":{"subtype":"success","request_id":"mortise-4","#
      + #""response":{"mode":"plan"}}}"#

    #expect(ClaudeWireMessage.parse(line: line) == .permissionModeSet("plan", requestID: "mortise-4"))
  }

  @Test(arguments: [
    #"{"type":"control_response","response":{"subtype":"error","error":"Cannot set permission mode"}}"#,
    #"{"type":"control_response","response":{"subtype":"success","response":{"mode":"plan"}}}"#,
  ])
  func aRefusalOrAPermissionModeReplyThatNamesNoRequestIsNotRead(line: String) {
    #expect(ClaudeWireMessage.parse(line: line) == nil)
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
          ClaudeWireMessage.Assistant(messageID: "msg_1", blocks: [.text(text)], subagentID: nil)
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
