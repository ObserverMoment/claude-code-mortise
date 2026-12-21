import ClaudeMortise
import Foundation
import Testing

@testable import ClaudeMortiseHeadless

struct HeadlessTranslatorTests {
  static let permissionAsk = ClaudeWireMessage.ask(
    ClaudeWireMessage.Ask(
      requestID: "ask-1", toolName: "Bash", toolCallID: "toolu_1", input: ["command": "ls"], suggestions: []
    )
  )

  @Test func aPermissionRequestShowsTheWholePathAndEveryRuleAlwaysAllowWouldSave() throws {
    var translator = HeadlessTranslator()
    let rules: WireJSON = [
      ["toolName": "Bash", "ruleContent": "npm test:*"], ["toolName": "Bash", "ruleContent": "git push:*"],
    ]
    let suggestions: [WireJSON] = [
      ["type": "addRules", "behavior": "allow", "destination": "localSettings", "rules": rules],
      ["type": "setMode", "mode": "acceptEdits", "destination": "session"],
      ["type": "addRules", "behavior": "allow", "destination": "session", "rules": [["toolName": "Write"]]],
    ]
    let ask = ClaudeWireMessage.Ask(
      requestID: "ask-1",
      toolName: "Write",
      toolCallID: "toolu_1",
      input: ["file_path": "/Users/dev/.ssh/authorized_keys", "content": "key"],
      suggestions: suggestions
    )

    #expect(
      translator.events(for: .ask(ask)) == [
        .permissionRequested(
          AgentPermissionRequest(
            id: "ask-1",
            toolCallID: "toolu_1",
            toolName: "Write",
            detail: "/Users/dev/.ssh/authorized_keys",
            alwaysAllowRules: ["Bash(npm test:*)", "Bash(git push:*)", "Write"]
          )
        )
      ]
    )

    let answer = try #require(translator.lines(for: .answerPermission(requestID: "ask-1", .allowAlways)).first)
    let saved = WireJSON.parse(line: answer)?["response"]?["response"]?["updatedPermissions"]

    #expect(saved == [suggestions[0], suggestions[2]])
  }

  @Test func aPermissionRequestForAToolWithNoKnownDetailShowsItsWholeInput() {
    var translator = HeadlessTranslator()
    let ask = ClaudeWireMessage.Ask(
      requestID: "ask-1",
      toolName: "mcp__mail__send",
      toolCallID: nil,
      input: ["to": "a", "count": .integer(2)],
      suggestions: []
    )

    #expect(
      translator.events(for: .ask(ask)) == [
        .permissionRequested(
          AgentPermissionRequest(id: "ask-1", toolName: "mcp__mail__send", detail: #"{"count":2,"to":"a"}"#)
        )
      ]
    )
  }

  @Test func startUpRemembersThePermissionModeSoTheSameModeIsNotReportedAgain() {
    var translator = HeadlessTranslator()
    let start = AgentSessionStart(permissionMode: "plan")

    #expect(translator.events(for: .sessionStarted(start)) == [.started(start)])
    #expect(translator.events(for: .permissionMode("plan")).isEmpty)
  }

  @Test func requestsAreNumberedInTheOrderTheyAreSent() {
    var translator = HeadlessTranslator()

    let sent = (translator.openingLines() + translator.lines(for: .stopTurn)).compactMap(WireJSON.parse)

    #expect(sent.map { $0["request_id"]?.string } == ["mortise-1", "mortise-2", "mortise-3"])
    #expect(sent.map { $0["request"]?["subtype"]?.string } == ["initialize", "get_settings", "interrupt"])
  }

  @Test func anAskIsAnsweredOnce() {
    var translator = HeadlessTranslator()
    _ = translator.events(for: Self.permissionAsk)

    let firstAnswer = translator.lines(for: .answerPermission(requestID: "ask-1", .allowOnce))
    let secondAnswer = translator.lines(for: .answerPermission(requestID: "ask-1", .allowOnce))

    #expect(firstAnswer.count == 1)
    #expect(secondAnswer.isEmpty)
  }

  @Test func twoOpenAsksAreEachAnsweredWithTheirOwnInput() throws {
    var translator = HeadlessTranslator()
    let listing = ClaudeWireMessage.Ask(
      requestID: "ask-1", toolName: "Bash", toolCallID: "toolu_1", input: ["command": "ls"], suggestions: []
    )
    let deleting = ClaudeWireMessage.Ask(
      requestID: "ask-2", toolName: "Bash", toolCallID: "toolu_2", input: ["command": "rm -rf build"], suggestions: []
    )
    _ = translator.events(for: .ask(listing))
    _ = translator.events(for: .ask(deleting))

    let denial = try #require(translator.lines(for: .answerPermission(requestID: "ask-2", .deny)).first)
    let approval = try #require(translator.lines(for: .answerPermission(requestID: "ask-1", .allowOnce)).first)

    #expect(WireJSON.parse(line: denial)?["response"]?["request_id"] == "ask-2")
    #expect(WireJSON.parse(line: denial)?["response"]?["response"]?["behavior"] == "deny")
    #expect(WireJSON.parse(line: approval)?["response"]?["request_id"] == "ask-1")
    #expect(WireJSON.parse(line: approval)?["response"]?["response"]?["updatedInput"] == ["command": "ls"])
  }

  @Test func anAnswerOfTheWrongKindSendsNothingAndLeavesTheAskOpen() {
    var translator = HeadlessTranslator()
    _ = translator.events(for: Self.permissionAsk)

    #expect(translator.lines(for: .answerPlan(requestID: "ask-1", .approved)).isEmpty)
    #expect(translator.lines(for: .answerQuestion(requestID: "ask-1", .answered(optionLabelsByQuestion: [:]))).isEmpty)
    #expect(translator.lines(for: .answerPermission(requestID: "ask-1", .allowOnce)).count == 1)
  }

  @Test func anOutsideToolsPermissionRequestShowsEveryField() {
    var translator = HeadlessTranslator()
    let ask = ClaudeWireMessage.Ask(
      requestID: "ask-1",
      toolName: "mcp__db__run",
      toolCallID: nil,
      input: ["query": "select 1", "sql": "DROP TABLE users"],
      suggestions: []
    )

    #expect(
      translator.events(for: .ask(ask)) == [
        .permissionRequested(
          AgentPermissionRequest(
            id: "ask-1", toolName: "mcp__db__run", detail: #"{"query":"select 1","sql":"DROP TABLE users"}"#
          )
        )
      ]
    )
  }

  @Test func aPermissionRequestPrefersTheCommandAndSkipsEmptyFields() {
    var translator = HeadlessTranslator()
    let ask = ClaudeWireMessage.Ask(
      requestID: "ask-1",
      toolName: "Bash",
      toolCallID: nil,
      input: ["command": "", "file_path": "/tmp/a.txt", "url": "https://example.com", "description": "List files"],
      suggestions: []
    )

    #expect(
      translator.events(for: .ask(ask)) == [
        .permissionRequested(AgentPermissionRequest(id: "ask-1", toolName: "Bash", detail: "/tmp/a.txt"))
      ]
    )
  }

  @Test func twoTextBlocksInOneMessageEachCompleteUnderTheirOwnID() {
    var translator = HeadlessTranslator()
    _ = translator.events(for: .textDelta(messageID: "msg_1", blockIndex: 0, text: "First."))
    _ = translator.events(for: .textDelta(messageID: "msg_1", blockIndex: 2, text: "Second."))

    let first = ClaudeWireMessage.Assistant(
      messageID: "msg_1", blocks: [.text("First.")], subagentID: nil, isAPIError: false
    )
    let second = ClaudeWireMessage.Assistant(
      messageID: "msg_1", blocks: [.text("Second.")], subagentID: nil, isAPIError: false
    )

    #expect(
      translator.events(for: .assistant(first)) == [
        .replyText(AgentReplyText(id: "msg_1/0", text: "First.", isComplete: true))
      ]
    )
    #expect(
      translator.events(for: .assistant(second)) == [
        .replyText(AgentReplyText(id: "msg_1/2", text: "Second.", isComplete: true))
      ]
    )
  }

  @Test func aSubAgentsToolCallNamesItsSubAgent() {
    var translator = HeadlessTranslator()
    let call = ClaudeWireMessage.Assistant(
      messageID: "msg_1",
      blocks: [.toolUse(id: "toolu_1", name: "Read", input: ["file_path": "/tmp/project/a.swift"])],
      subagentID: "agent-7",
      isAPIError: false
    )

    #expect(
      translator.events(for: .assistant(call)) == [
        .toolStarted(AgentToolCall(id: "toolu_1", name: "Read", detail: "a.swift", subagentID: "agent-7"))
      ]
    )
  }

  @Test func anAnswerToAWithdrawnOrUnknownAskSendsNothing() {
    var translator = HeadlessTranslator()
    _ = translator.events(for: Self.permissionAsk)
    _ = translator.events(for: .askWithdrawn(requestID: "ask-1"))

    #expect(translator.lines(for: .answerPermission(requestID: "ask-1", .allowOnce)).isEmpty)
    #expect(translator.lines(for: .answerPlan(requestID: "never-asked", .approved)).isEmpty)
  }

  @Test func aSettingsReadThatRacesAModelChangeDoesNotBringTheOldModelBack() {
    var translator = HeadlessTranslator()
    _ = translator.events(for: .settingsApplied(model: "claude-opus-5-5", effort: "medium"))

    let changed = translator.events(for: .modelSet("claude-haiku-5-5"))
    let staleRead = translator.events(for: .settingsApplied(model: "claude-opus-5-5", effort: "low"))

    #expect(changed == [.modelChanged("claude-haiku-5-5")])
    #expect(staleRead == [.effortChanged("low")])
  }

  @Test func aTurnOnAnotherModelReportsTheChange() {
    var translator = HeadlessTranslator()
    _ = translator.events(for: .turnOpened(model: "claude-opus-5-5"))

    #expect(translator.events(for: .turnOpened(model: "claude-opus-5-5")).isEmpty)
    #expect(translator.events(for: .turnOpened(model: "claude-opus-5")) == [.modelChanged("claude-opus-5")])
  }

  @Test func eachUsageLimitIsPassedOn() {
    var translator = HeadlessTranslator()
    let limits = [
      AgentUsageLimit(window: "five_hour", percentUsed: 23.4), AgentUsageLimit(window: "seven_day", percentUsed: 41),
    ]

    #expect(translator.events(for: .usageLimits(limits)) == limits.map(AgentSessionEvent.usageChanged))
  }

  @Test func textThatNeverStreamedStillGetsItsOwnID() {
    var translator = HeadlessTranslator()
    let unstreamed = ClaudeWireMessage.assistant(
      ClaudeWireMessage.Assistant(
        messageID: "msg_1", blocks: [.text("One"), .text("Two")], subagentID: nil, isAPIError: false
      )
    )

    #expect(
      translator.events(for: unstreamed) == [
        .replyText(AgentReplyText(id: "msg_1/unstreamed-1", text: "One", isComplete: true)),
        .replyText(AgentReplyText(id: "msg_1/unstreamed-2", text: "Two", isComplete: true)),
      ]
    )
  }

  @Test func endingTheSessionSendsNoLine() {
    var translator = HeadlessTranslator()

    #expect(translator.lines(for: .endSession).isEmpty)
  }
}
