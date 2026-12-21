import ClaudeMortise
import Foundation
import Testing

@testable import ClaudeMortiseHeadless

struct ClaudeWireMessageTests {
  @Test func aUsageLimitLineCarriesItsWindowShareAndResetTime() {
    let line =
      #"{"type":"rate_limit_event","rate_limit_info":"#
      + #"{"status":"allowed","rateLimitType":"five_hour","utilization":0.42,"resetsAt":1797856000}}"#

    #expect(
      ClaudeWireMessage.parse(line: line)
        == .usageLimit(
          AgentUsageLimit(
            window: "five_hour", utilization: 0.42, resetsAt: Date(timeIntervalSince1970: 1_797_856_000)
          )
        )
    )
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

  @Test(arguments: ["", "not json", #"{"type":"something_new"}"#, #"{"type":"system","subtype":"something_new"}"#])
  func linesTheEngineDoesNotKnowAreSkipped(line: String) {
    #expect(ClaudeWireMessage.parse(line: line) == nil)
  }

  @Test func aRequestOtherThanAPermissionAskIsSkipped() {
    let line = #"{"type":"control_request","request_id":"r1","request":{"subtype":"hook_callback"}}"#

    #expect(ClaudeWireMessage.parse(line: line) == nil)
  }
}

struct WireJSONTests {
  @Test func encodesOnOneLineWithSortedKeysAndPlainSlashes() {
    let json: WireJSON = ["b": ["path": "/tmp/a"], "a": ["x", true, .null]]

    #expect(json.encodedLine == #"{"a":["x",true,null],"b":{"path":"/tmp/a"}}"#)
  }

  @Test func whatItEncodesItParsesBack() {
    let json: WireJSON = ["text": "a\u{2028}b\n", "count": .number(2.5), "done": false, "items": [.null, "x"]]

    #expect(WireJSON.parse(line: json.encodedLine) == json)
  }
}
