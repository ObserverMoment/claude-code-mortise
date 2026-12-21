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
