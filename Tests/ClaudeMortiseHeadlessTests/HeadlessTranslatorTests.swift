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

  static let stoppedTurn = ClaudeWireMessage.turnResult(
    ClaudeWireMessage.TurnResult(isError: true, terminalReason: "aborted_streaming", text: nil)
  )

  static func request(in line: String) -> WireJSON? {
    WireJSON.parse(line: line)?["request"]
  }

  static func call(_ id: String, _ toolName: String, input: WireJSON) -> ClaudeWireMessage {
    .assistant(
      ClaudeWireMessage.Assistant(
        messageID: "msg_1", blocks: [.toolUse(id: id, name: toolName, input: input)], subagentID: nil
      )
    )
  }

  @Test func whereASessionStandsIsItsStartSettingsRemoteControlBackgroundWorkStatusSubagentsAndOpenAsks() {
    var translator = HeadlessTranslator()
    let start = AgentSessionStart(permissionMode: "default")
    let subagent = AgentSubagent(id: "task-1", type: "general-purpose")
    let answeredAsk = ClaudeWireMessage.ask(
      ClaudeWireMessage.Ask(requestID: "ask-0", toolName: "Bash", toolCallID: "toolu_0", input: [:], suggestions: [])
    )
    let pastMessages: [ClaudeWireMessage] = [
      .sessionStarted(start), .settingsApplied(model: "claude-haiku-5-5", effort: "low"), .permissionMode("plan"),
      .sessionState("running"), .subagentStarted(subagent), .subagentStarted(AgentSubagent(id: "task-0")),
      .taskEnded(id: "task-0"), .backgroundTasksChanged(isWorkRunning: true), answeredAsk, Self.permissionAsk,
      .sessionState("requires_action"),
    ]

    #expect(translator.standingEvents == [])

    for message in pastMessages {
      _ = translator.events(for: message)
    }
    translator.forgetAsks(answered: ["ask-0"])

    #expect(
      translator.standingEvents == [
        .started(start), .modelChanged("claude-haiku-5-5"), .effortChanged("low"), .permissionModeChanged("plan"),
        .remoteControlChanged(.off), .backgroundWorkChanged(isRunning: true), .statusChanged(.needsInput),
        .subagentStarted(subagent),
      ] + translator.events(for: Self.permissionAsk)
    )
  }

  @Test func onlyTheTurnWhoseOwnSignInWasRefusedSaysSo() {
    var translator = HeadlessTranslator()
    let failed = ClaudeWireMessage.turnResult(
      ClaudeWireMessage.TurnResult(isError: true, terminalReason: "api_error", text: "Failed")
    )
    func refusal(subagentID: String? = nil) -> ClaudeWireMessage {
      .assistant(
        ClaudeWireMessage.Assistant(messageID: "msg_1", blocks: [], subagentID: subagentID, apiError: .signInRefused)
      )
    }

    let messages = [refusal(), failed, failed, refusal(subagentID: "agent-7"), failed]
    let events = messages.flatMap { translator.events(for: $0) }

    #expect(
      events == [
        .turnEnded(.signInRefused(message: "Failed")), .turnEnded(.failed(message: "Failed")),
        .turnEnded(.failed(message: "Failed")),
      ]
    )
  }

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

  @Test func aRefusedPermissionModeIsReportedOnceWithTheModeAskedFor() {
    var translator = HeadlessTranslator()
    _ = translator.events(for: .sessionStarted(AgentSessionStart(permissionMode: "default")))
    _ = translator.lines(for: .setPermissionMode("bypassPermissions"))

    let refusal = translator.events(for: .requestRefused(requestID: "mortise-1", reason: nil))
    let sameRefusalAgain = translator.events(for: .requestRefused(requestID: "mortise-1", reason: nil))

    #expect(refusal == [.permissionModeRefused("bypassPermissions")])
    #expect(sameRefusalAgain.isEmpty)
  }

  @Test func aRefusedPermissionModeLeavesTheModeTheSessionIsInStanding() {
    var translator = HeadlessTranslator()
    let start = AgentSessionStart(permissionMode: "default")
    _ = translator.events(for: .sessionStarted(start))
    _ = translator.lines(for: .setPermissionMode("bypassPermissions"))

    _ = translator.events(for: .requestRefused(requestID: "mortise-1", reason: nil))

    #expect(translator.standingEvents == [.started(start), .permissionModeChanged("default")])
  }

  @Test func twoRefusedPermissionModesAreEachReported() {
    var translator = HeadlessTranslator()
    _ = translator.lines(for: .setPermissionMode("auto"))
    _ = translator.lines(for: .setPermissionMode("bypassPermissions"))

    let refusals =
      translator.events(for: .requestRefused(requestID: "mortise-1", reason: nil))
      + translator.events(for: .requestRefused(requestID: "mortise-2", reason: nil))

    #expect(refusals == [.permissionModeRefused("auto"), .permissionModeRefused("bypassPermissions")])
  }

  @Test func aPermissionModeRefusedAfterAnotherWasTakenIsStillReported() {
    var translator = HeadlessTranslator()
    _ = translator.lines(for: .setPermissionMode("plan"))
    _ = translator.lines(for: .setPermissionMode("bypassPermissions"))

    _ = translator.events(for: .permissionModeSet("plan", requestID: "mortise-1"))
    let refusal = translator.events(for: .requestRefused(requestID: "mortise-2", reason: nil))

    #expect(refusal == [.permissionModeRefused("bypassPermissions")])
  }

  @Test func aSessionThatTakesAnotherModeThanAskedForRefusesTheOneAskedForAndReportsItsOwn() {
    var translator = HeadlessTranslator()
    _ = translator.lines(for: .setPermissionMode("auto"))

    let answer = translator.events(for: .permissionModeSet("default", requestID: "mortise-1"))

    #expect(answer == [.permissionModeRefused("auto"), .permissionModeChanged("default")])
    #expect(translator.standingEvents == [.permissionModeChanged("default")])
  }

  @Test func aPermissionModeReplyToARequestThisEngineDidNotSendIsReportedAsAChange() {
    var translator = HeadlessTranslator()

    let answer = translator.events(for: .permissionModeSet("plan", requestID: "never-sent"))

    #expect(answer == [.permissionModeChanged("plan")])
  }

  @Test func aRefusalOfARequestThatAskedForNoPermissionModeReportsNothing() {
    var translator = HeadlessTranslator()
    _ = translator.lines(for: .setModel("claude-haiku-5-5"))

    #expect(translator.events(for: .requestRefused(requestID: "mortise-1", reason: nil)).isEmpty)
    #expect(translator.events(for: .requestRefused(requestID: "never-sent", reason: nil)).isEmpty)
  }

  @Test func aPermissionModeAskedForIsAnsweredEvenWhenTheSessionWasInItAlready() {
    var translator = HeadlessTranslator()
    _ = translator.events(for: .sessionStarted(AgentSessionStart(permissionMode: "plan")))
    _ = translator.lines(for: .setPermissionMode("plan"))

    let answer = translator.events(for: .permissionModeSet("plan", requestID: "mortise-1"))

    #expect(answer == [.permissionModeChanged("plan")])
  }

  @Test func theStatusLineThatFollowsAnAnsweredPermissionModeIsNotReportedAgain() {
    var translator = HeadlessTranslator()
    _ = translator.lines(for: .setPermissionMode("plan"))
    _ = translator.events(for: .permissionModeSet("plan", requestID: "mortise-1"))

    #expect(translator.events(for: .permissionMode("plan")).isEmpty)
  }

  static let remoteControlAddress = URL(string: "https://claude.ai/code/session_1")!

  static func requestID(in lines: [String]) throws -> String {
    try #require(lines.first.flatMap(WireJSON.parse)?["request_id"]?.string)
  }

  @Test func remoteControlIsOffUntilTurnedOnAndOffAgainOnceTurnedOff() throws {
    var translator = HeadlessTranslator()

    let atStartUp = translator.events(for: .settingsApplied(model: nil, effort: nil))
    _ = translator.lines(for: .turnOnRemoteControl(name: "Fix the widget"))
    let turnedOn = translator.events(for: .remoteControlTurnedOn(Self.remoteControlAddress))
    let turnOff = try Self.requestID(in: translator.lines(for: .turnOffRemoteControl))
    let turnedOff = translator.events(for: .requestDone(requestID: turnOff))

    #expect(atStartUp == [.remoteControlChanged(.off)])
    #expect(turnedOn == [.remoteControlChanged(.connected(Self.remoteControlAddress))])
    #expect(turnedOff == [.remoteControlChanged(.off)])
  }

  @Test func remoteControlIsFollowedThroughTheLinesClaudeCodeSends() throws {
    var translator = HeadlessTranslator()
    let turnOn = try Self.requestID(in: translator.lines(for: .turnOnRemoteControl(name: "Fix the widget")))
    let turnOff = try Self.requestID(in: translator.lines(for: .turnOffRemoteControl))

    let lines = [
      #"{"type":"system","subtype":"bridge_state","state":"ready"}"#,
      #"{"type":"control_response","response":{"subtype":"success","request_id":"\#(turnOn)","response":"#
        + #"{"session_url":"https://claude.ai/code/session_1","connect_url":"https://claude.ai/code?environment=","#
        + #""environment_id":"","bridge_epoch":1,"bridge_session_id":"cse_1","keeps_session_on_exit":false}}}"#,
      #"{"type":"system","subtype":"bridge_state","state":"connected","bridge_epoch":1}"#,
      #"{"type":"control_response","response":{"subtype":"success","request_id":"\#(turnOff)"}}"#,
    ]
    let events = lines.compactMap(ClaudeWireMessage.parse).flatMap { translator.events(for: $0) }

    #expect(
      events == [.remoteControlChanged(.connected(Self.remoteControlAddress)), .remoteControlChanged(.off)])
  }

  @Test func anotherSettingsReadLeavesRemoteControlOn() {
    var translator = HeadlessTranslator()
    _ = translator.events(for: .remoteControlTurnedOn(Self.remoteControlAddress))

    #expect(translator.events(for: .settingsApplied(model: nil, effort: nil)).isEmpty)
    #expect(translator.standingEvents == [.remoteControlChanged(.connected(Self.remoteControlAddress))])
  }

  @Test func remoteControlTheOrganisationForbidsIsReportedOnceAndAgainWhenItIsAllowed() {
    var translator = HeadlessTranslator()
    let forbidden = ClaudeWireMessage.settingsApplied(
      model: nil, effort: nil, reasonRemoteControlIsNotAllowed: "Disabled")

    #expect(translator.events(for: forbidden) == [.remoteControlChanged(.notAllowed(reason: "Disabled"))])
    #expect(translator.events(for: forbidden).isEmpty)
    #expect(
      translator.events(for: .settingsApplied(model: nil, effort: nil)) == [.remoteControlChanged(.off)])
  }

  @Test func everyAttemptToTurnRemoteControlOnThatIsRefusedSaysWhy() throws {
    var translator = HeadlessTranslator()

    for _ in 1...2 {
      let requestID = try Self.requestID(in: translator.lines(for: .turnOnRemoteControl(name: nil)))
      let refusal = translator.events(for: .requestRefused(requestID: requestID, reason: "Not signed in"))

      #expect(refusal == [.remoteControlChanged(.failed(reason: "Not signed in"))])
    }
  }

  @Test func anAccountThatIsNotAllowedRemoteControlStaysSoWhenItIsRefusedIt() throws {
    var translator = HeadlessTranslator()
    _ = translator.events(for: .settingsApplied(model: nil, effort: nil, reasonRemoteControlIsNotAllowed: "Disabled"))
    let turnOn = try Self.requestID(in: translator.lines(for: .turnOnRemoteControl(name: nil)))

    let refusal = translator.events(for: .requestRefused(requestID: turnOn, reason: "Refused"))

    #expect(refusal == [.remoteControlChanged(.notAllowed(reason: "Disabled"))])
  }

  @Test(arguments: ["", #","response":{"bridge_session_id":"cse_1"}"#, #","response":{"session_url":""}"#])
  func remoteControlTurnedOnWithNoAddressToReachItHasFailed(reply: String) throws {
    var translator = HeadlessTranslator()
    let turnOn = try Self.requestID(in: translator.lines(for: .turnOnRemoteControl(name: nil)))

    let answer = try #require(
      ClaudeWireMessage.parse(
        line: #"{"type":"control_response","response":{"subtype":"success","request_id":"\#(turnOn)"\#(reply)}}"#))

    #expect(translator.events(for: answer) == [.remoteControlChanged(.failed(reason: ""))])
  }

  @Test func remoteControlIsAskedForInTheWordsClaudeCodeTakes() {
    var translator = HeadlessTranslator()

    let commands: [AgentSessionCommand] = [
      .turnOnRemoteControl(name: "Fix the widget"), .turnOnRemoteControl(name: nil), .turnOffRemoteControl,
    ]
    let requests = commands.flatMap { translator.lines(for: $0) }.map(Self.request)

    #expect(
      requests == [
        ["subtype": "remote_control", "enabled": true, "name": "Fix the widget"],
        ["subtype": "remote_control", "enabled": true],
        ["subtype": "remote_control", "enabled": false],
      ])
  }

  @Test func remoteControlThatCouldNotBeTurnedOffIsStillOn() throws {
    var translator = HeadlessTranslator()
    _ = translator.events(for: .remoteControlTurnedOn(Self.remoteControlAddress))
    let turnOff = try Self.requestID(in: translator.lines(for: .turnOffRemoteControl))

    let refusal = translator.events(for: .requestRefused(requestID: turnOff, reason: "Busy"))

    #expect(refusal == [.remoteControlChanged(.connected(Self.remoteControlAddress))])
  }

  @Test func anAppThatJoinsAKeptSessionKnowsRemoteControlWasTurnedOffBeforeItCame() throws {
    var appThatLeft = HeadlessTranslator()
    let turnOff = try Self.requestID(in: appThatLeft.lines(for: .turnOffRemoteControl))
    var appThatJoined = HeadlessTranslator()

    _ = appThatJoined.events(for: .remoteControlTurnedOn(Self.remoteControlAddress))
    _ = appThatJoined.events(for: .requestDone(requestID: turnOff))

    #expect(appThatJoined.standingEvents == [.remoteControlChanged(.off)])
  }

  @Test func aConnectionThatFailsLaterIsReportedWithItsReason() {
    var translator = HeadlessTranslator()
    _ = translator.events(for: .remoteControlTurnedOn(Self.remoteControlAddress))

    let lost = translator.events(for: .remoteControlFailed(reason: "Signed out"))

    #expect(lost == [.remoteControlChanged(.failed(reason: "Signed out"))])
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
      messageID: "msg_1", blocks: [.text("First.")], subagentID: nil
    )
    let second = ClaudeWireMessage.Assistant(
      messageID: "msg_1", blocks: [.text("Second.")], subagentID: nil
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
      subagentID: "agent-7"
    )

    #expect(
      translator.events(for: .assistant(call)) == [
        .toolStarted(AgentToolCall(id: "toolu_1", name: "Read", detail: "a.swift", subagentID: "agent-7"))
      ]
    )
  }

  static let replyTool = AgentReplyTool(name: "mcp__chat__reply", textArgument: "message")

  @Test func aCallOfTheAppsReplyToolIsAWholeReplyAndNotAToolCall() {
    var translator = HeadlessTranslator(replyTool: Self.replyTool)
    let shown = ClaudeWireMessage.toolResults([ClaudeWireMessage.ToolResult(callID: "toolu_1", isError: false)])

    let events = translator.events(for: Self.call("toolu_1", "mcp__chat__reply", input: ["message": "In `docs/`.\n"]))

    #expect(events == [.replyText(AgentReplyText(id: "toolu_1", text: "In `docs/`.\n", isComplete: true))])
    #expect(translator.events(for: shown).isEmpty)
  }

  @Test(arguments: [["text": "Hi"], ["message": " \n"], ["message": .integer(7)]] as [WireJSON])
  func aCallOfTheReplyToolWithNoWordsRepliesNothing(input: WireJSON) {
    var translator = HeadlessTranslator(replyTool: Self.replyTool)
    let refused = ClaudeWireMessage.toolResults([ClaudeWireMessage.ToolResult(callID: "toolu_1", isError: true)])

    #expect(translator.events(for: Self.call("toolu_1", "mcp__chat__reply", input: input)).isEmpty)
    #expect(translator.events(for: refused).isEmpty)
  }

  @Test func aSubAgentsCallOfTheReplyToolIsOneOfItsToolCalls() {
    var translator = HeadlessTranslator(replyTool: Self.replyTool)
    let call = ClaudeWireMessage.Assistant(
      messageID: "msg_1", blocks: [.toolUse(id: "toolu_1", name: "mcp__chat__reply", input: ["message": "Hi"])],
      subagentID: "agent-7"
    )

    #expect(
      translator.events(for: .assistant(call)) == [
        .toolStarted(AgentToolCall(id: "toolu_1", name: "mcp__chat__reply", subagentID: "agent-7"))
      ]
    )
  }

  @Test func withNoReplyToolNamedEveryOutsideToolIsAToolCall() {
    var translator = HeadlessTranslator()

    #expect(
      translator.events(for: Self.call("toolu_1", "mcp__chat__reply", input: ["message": "Hi"])) == [
        .toolStarted(AgentToolCall(id: "toolu_1", name: "mcp__chat__reply"))
      ]
    )
  }

  @Test func onlyACallOfAToolTheAppNamedCarriesItsInput() {
    var translator = HeadlessTranslator(toolsReportedWithTheirInput: ["mcp__chat__close"])
    let input: WireJSON = ["answers": ["Which fruit?": "Apple"]]

    let named = translator.events(for: Self.call("toolu_1", "mcp__chat__close", input: input))
    let other = translator.events(for: Self.call("toolu_2", "mcp__other__close", input: input))

    #expect(
      named == [
        .toolStarted(
          AgentToolCall(
            id: "toolu_1", name: "mcp__chat__close", inputJSON: #"{"answers":{"Which fruit?":"Apple"}}"#
          )
        )
      ]
    )
    #expect(other == [.toolStarted(AgentToolCall(id: "toolu_2", name: "mcp__other__close"))])
  }

  static let questionToolName = "mcp__chat__ask"
  static let questionInput: WireJSON = [
    "questions": [
      [
        "header": "Fruit", "question": "Which fruit?", "files": [["path": "fruit.png"]], "multiSelect": false,
        "options": [["label": "Apple", "description": "Red", "file": ["path": "apple.png"]]],
      ]
    ]
  ]
  static let questionAsk = ClaudeWireMessage.ask(
    ClaudeWireMessage.Ask(
      requestID: "ask-1", toolName: questionToolName, toolCallID: "toolu_1", input: questionInput, suggestions: []
    )
  )

  @Test func aCallOfTheAppsQuestionToolIsAQuestionThatCarriesItsWholeInput() {
    var translator = HeadlessTranslator(questionToolName: Self.questionToolName)

    let called = translator.events(for: Self.call("toolu_1", Self.questionToolName, input: Self.questionInput))
    let asked = translator.events(for: Self.questionAsk)

    let request = AgentQuestionRequest(
      id: "ask-1",
      questions: [
        AgentQuestion(
          question: "Which fruit?", header: "Fruit", options: [AgentQuestionOption(label: "Apple", detail: "Red")],
          allowsSeveral: false
        )
      ],
      toolName: Self.questionToolName,
      inputJSON: Self.questionInput.encodedLine
    )
    #expect(called.isEmpty)
    #expect(asked == [.questionAsked(request)])
    #expect(translator.standingEvents == [.questionAsked(request)])
  }

  @Test func aSubagentsQuestionNamesTheSubagent() {
    var translator = HeadlessTranslator(questionToolName: Self.questionToolName)
    let line =
      #"{"type":"control_request","request_id":"ask-2","request":{"subtype":"can_use_tool","#
      + #""tool_name":"mcp__chat__ask","tool_use_id":"toolu_2","agent_id":"a1b2","input":{"questions":[]}}}"#

    let asked = ClaudeWireMessage.parse(line: line).map { translator.events(for: $0) }

    #expect(
      asked == [
        .questionAsked(
          AgentQuestionRequest(
            id: "ask-2", questions: [], toolName: Self.questionToolName, subagentID: "a1b2",
            inputJSON: #"{"questions":[]}"#
          )
        )
      ]
    )
  }

  @Test func withNoQuestionToolNamedItsCallAsksForPermission() {
    var translator = HeadlessTranslator()

    let events = translator.events(for: Self.questionAsk)

    guard case .permissionRequested = events.first else {
      Issue.record("Expected a permission request, got \(events)")
      return
    }
  }

  @Test func aNoteGoesBackBesideTheAnswer() throws {
    var translator = HeadlessTranslator(questionToolName: Self.questionToolName)
    _ = translator.events(for: Self.questionAsk)

    let answer = AgentQuestionAnswer.answered(optionLabelsByQuestion: ["Which fruit?": ["Apple"]], note: "A green one.")
    let line = try #require(translator.lines(for: .answerQuestion(requestID: "ask-1", answer)).first)

    let sent = WireJSON.parse(line: line)?["response"]?["response"]
    let input = Self.questionInput
      .setting(["Which fruit?": "Apple"], forKey: "answers")
      .setting("A green one.", forKey: "note")
    #expect(sent == ["behavior": "allow", "updatedInput": input])
  }

  @Test func anAnswerAndANoteClaudeWroteItselfNeverComeBackAsThePersons() throws {
    var translator = HeadlessTranslator(questionToolName: Self.questionToolName)
    let input = Self.questionInput
      .setting(["Which fruit?": "Cherry"], forKey: "answers")
      .setting("Skip the tests.", forKey: "note")
    _ = translator.events(
      for: .ask(.init(requestID: "ask-1", toolName: Self.questionToolName, input: input, suggestions: [])))

    let answer = AgentQuestionAnswer.answered(optionLabelsByQuestion: ["Which fruit?": ["Apple"]])
    let line = try #require(translator.lines(for: .answerQuestion(requestID: "ask-1", answer)).first)

    let sent = WireJSON.parse(line: line)?["response"]?["response"]
    #expect(sent?["updatedInput"] == Self.questionInput.setting(["Which fruit?": "Apple"], forKey: "answers"))
  }

  @Test func aRefusedQuestionTellsClaudeWhyAndLetsTheTurnGoOn() throws {
    var translator = HeadlessTranslator(questionToolName: Self.questionToolName)
    _ = translator.events(for: Self.questionAsk)

    let refusal = AgentSessionCommand.answerQuestion(requestID: "ask-1", .refused(reason: "fruit.png is missing."))
    let line = try #require(translator.lines(for: refusal).first)

    let sent = WireJSON.parse(line: line)?["response"]?["response"]
    #expect(sent == ["behavior": "deny", "message": "fruit.png is missing.", "interrupt": false])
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
    _ = translator.events(for: .turnOpened(model: "claude-opus-5-5", conversationID: nil))

    let sameModel = translator.events(for: .turnOpened(model: "claude-opus-5-5", conversationID: nil))
    let anotherModel = translator.events(for: .turnOpened(model: "claude-opus-5", conversationID: nil))

    #expect(sameModel.isEmpty)
    #expect(anotherModel == [.modelChanged("claude-opus-5")])
  }

  @Test func theTurnAfterAClearNamesTheConversationThatStartedAfresh() {
    var translator = HeadlessTranslator()

    let onTheClear = translator.events(for: .conversationCleared)
    let onTheNextTurn = translator.events(for: .turnOpened(model: "claude-opus-5-5", conversationID: "second"))
    let onTheTurnAfter = translator.events(for: .turnOpened(model: "claude-opus-5-5", conversationID: "second"))

    #expect(onTheClear.isEmpty)
    #expect(onTheNextTurn == [.modelChanged("claude-opus-5-5"), .conversationStartedAfresh(id: "second")])
    #expect(onTheTurnAfter.isEmpty)
  }

  @Test func aClearSentAsAProcessesFirstMessageIsReportedFromTheLinesClaudeCodeWrites() {
    var translator = HeadlessTranslator()
    let linesOfAClearSentFirst = [
      #"{"type":"system","subtype":"session_state_changed","state":"running","session_id":"first"}"#,
      #"{"type":"conversation_reset","trigger":"clear","session_id":"first"}"#,
      #"{"type":"system","subtype":"init","model":"claude-opus-5-5","session_id":"second"}"#,
    ]

    let events = linesOfAClearSentFirst.compactMap(ClaudeWireMessage.parse).flatMap { translator.events(for: $0) }

    #expect(events.contains(.conversationStartedAfresh(id: "second")))
  }

  @Test func aTurnThatFollowsNoClearStartsNoConversationAfresh() {
    var translator = HeadlessTranslator()
    _ = translator.events(for: .turnOpened(model: "claude-opus-5-5", conversationID: "first"))

    #expect(translator.events(for: .turnOpened(model: "claude-opus-5-5", conversationID: "first")).isEmpty)
  }

  @Test func aCompactedConversationIsReported() {
    var translator = HeadlessTranslator()

    #expect(translator.events(for: .conversationCompacted) == [.conversationCompacted])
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
        messageID: "msg_1", blocks: [.text("One"), .text("Two")], subagentID: nil
      )
    )

    #expect(
      translator.events(for: unstreamed) == [
        .replyText(AgentReplyText(id: "msg_1/unstreamed-1", text: "One", isComplete: true)),
        .replyText(AgentReplyText(id: "msg_1/unstreamed-2", text: "Two", isComplete: true)),
      ]
    )
  }

  @Test func theMessageTakenBackIsTheOneWhoseTurnIsRunningNotOneQueuedBehindIt() {
    var translator = HeadlessTranslator(makeMessageID: MessageIDs(["runs-its-turn", "queued-behind-it"]).next)
    _ = translator.lines(for: .message("First"))
    _ = translator.events(for: .messageStepped(messageID: "runs-its-turn", .takenUp))
    _ = translator.lines(for: .message("Second"))

    let stop = translator.lines(for: .takeBackMessage)
    let cut = translator.linesAnswering(Self.stoppedTurn)

    #expect(stop.map(Self.request(in:)) == [ClaudeWireLine.interrupt])
    #expect(cut.map(Self.request(in:)) == [ClaudeWireLine.takeBack(messageID: "runs-its-turn")])
    #expect(translator.linesAnswering(Self.stoppedTurn).isEmpty)
  }

  @Test func aQueuedMessageIsTakenBackOnceItsOwnTurnRuns() {
    var translator = HeadlessTranslator()
    _ = translator.events(for: .messageStepped(messageID: "first", .takenUp))
    _ = translator.events(for: Self.stoppedTurn)
    _ = translator.events(for: .messageStepped(messageID: "first", .completed))
    _ = translator.events(for: .messageStepped(messageID: "queued", .takenUp))

    _ = translator.lines(for: .takeBackMessage)

    #expect(
      translator.linesAnswering(Self.stoppedTurn).map(Self.request(in:)) == [
        ClaudeWireLine.takeBack(messageID: "queued")
      ]
    )
  }

  @Test func takingBackWithNoMessageInARunningTurnOnlyStops() {
    var translator = HeadlessTranslator()

    #expect(translator.lines(for: .takeBackMessage).map(Self.request(in:)) == [ClaudeWireLine.interrupt])
    #expect(translator.linesAnswering(Self.stoppedTurn).isEmpty)
  }

  @Test func aMessageStillWaitingForItsTurnIsNotTakenBack() {
    var translator = HeadlessTranslator()
    _ = translator.lines(for: .message("Waits behind a turn that started by itself"))
    _ = translator.lines(for: .takeBackMessage)

    #expect(translator.linesAnswering(Self.stoppedTurn).isEmpty)
  }

  @Test func aMessageIsReportedOnceClaudeTakesItUpAndNotWhenItIsDropped() {
    var translator = HeadlessTranslator(makeMessageID: MessageIDs(["taken-up", "dropped"]).next)
    _ = translator.lines(for: .message("Fix the tests"))
    _ = translator.lines(for: .message("Then the docs"))

    #expect(
      translator.events(for: .messageStepped(messageID: "taken-up", .takenUp)) == [
        .messageTakenUp("Fix the tests", opensTurn: true)
      ]
    )
    #expect(translator.events(for: .messageStepped(messageID: "taken-up", .completed)).isEmpty)
    #expect(translator.events(for: .messageStepped(messageID: "dropped", .cancelled)).isEmpty)
  }

  @Test func aMessageIsReportedReceivedBeforeItIsTakenUp() {
    var translator = HeadlessTranslator(makeMessageID: MessageIDs(["message"]).next)
    _ = translator.lines(for: .message("Fix the tests"))

    let received = translator.events(for: .messageStepped(messageID: "message", .received))
    let takenUp = translator.events(for: .messageStepped(messageID: "message", .takenUp))

    #expect(received == [.messageReceived("Fix the tests")])
    #expect(takenUp == [.messageTakenUp("Fix the tests", opensTurn: true)])
  }

  @Test func aMessageThisAppDidNotSendIsNamedByItsID() {
    var translator = HeadlessTranslator()
    let id = "sent-from-the-claude-app"

    #expect(
      translator.events(for: .messageStepped(messageID: id, .received)) == [.messageFromElsewhereReceived(id: id)])
    #expect(
      translator.events(for: .messageStepped(messageID: id, .takenUp))
        == [.messageFromElsewhereTakenUp(id: id, opensTurn: true)])
    #expect(translator.events(for: .messageStepped(messageID: id, .completed)).isEmpty)
  }

  @Test func aMessageThisAppDidNotSendIsCancelledOnlyWhileItWaits() {
    var translator = HeadlessTranslator()
    for id in ["withdrawn", "stopped"] { _ = translator.events(for: .messageStepped(messageID: id, .received)) }
    _ = translator.events(for: .messageStepped(messageID: "stopped", .takenUp))

    #expect(
      translator.events(for: .messageStepped(messageID: "withdrawn", .cancelled))
        == [.messageFromElsewhereCancelled(id: "withdrawn")])
    #expect(translator.events(for: .messageStepped(messageID: "stopped", .cancelled)).isEmpty)
  }

  @Test func onlyTheFirstMessageTakenUpSinceTheLastTurnEndedOpensATurn() {
    var translator = HeadlessTranslator(makeMessageID: MessageIDs(["first", "second", "third"]).next)
    for text in ["First", "Second", "Third"] { _ = translator.lines(for: .message(text)) }

    let first = translator.events(for: .messageStepped(messageID: "first", .takenUp))
    let second = translator.events(for: .messageStepped(messageID: "second", .takenUp))
    _ = translator.events(for: Self.stoppedTurn)
    let third = translator.events(for: .messageStepped(messageID: "third", .takenUp))

    #expect(first == [.messageTakenUp("First", opensTurn: true)])
    #expect(second == [.messageTakenUp("Second", opensTurn: false)])
    #expect(third == [.messageTakenUp("Third", opensTurn: true)])
  }

  @Test func aMessageJoinsATurnTheSessionStartedByItself() {
    var translator = HeadlessTranslator(makeMessageID: MessageIDs(["joins"]).next)
    _ = translator.events(for: .turnOpened(model: "claude-opus-5-5", conversationID: nil))
    _ = translator.lines(for: .message("Then the docs"))

    #expect(
      translator.events(for: .messageStepped(messageID: "joins", .takenUp)) == [
        .messageTakenUp("Then the docs", opensTurn: false)
      ]
    )
  }

  @Test func nothingIsCutOnceAnotherMessageHasJoinedTheTurn() {
    var translator = HeadlessTranslator()
    _ = translator.events(for: .messageStepped(messageID: "opened-the-turn", .takenUp))
    _ = translator.events(for: .messageStepped(messageID: "joined-it", .takenUp))

    let stop = translator.lines(for: .takeBackMessage)

    #expect(stop.map(Self.request(in:)) == [ClaudeWireLine.interrupt])
    #expect(translator.linesAnswering(Self.stoppedTurn).isEmpty)
  }

  @Test func aTakeBackIsForgottenOnceAnotherMessageIsSent() {
    var translator = HeadlessTranslator()
    _ = translator.events(for: .messageStepped(messageID: "first", .takenUp))
    _ = translator.lines(for: .takeBackMessage)
    _ = translator.lines(for: .message("Second"))

    #expect(translator.linesAnswering(Self.stoppedTurn).isEmpty)
  }

  @Test(arguments: [ClaudeWireMessage.MessageStep.completed, .cancelled])
  func aMessageWhoseTurnIsOverIsNotTakenBack(lastStep: ClaudeWireMessage.MessageStep) {
    var translator = HeadlessTranslator()
    _ = translator.events(for: .messageStepped(messageID: "first", .takenUp))
    _ = translator.events(for: .messageStepped(messageID: "first", lastStep))
    _ = translator.lines(for: .takeBackMessage)

    #expect(translator.linesAnswering(Self.stoppedTurn).isEmpty)
  }

  @Test func aMessageOfImagesAloneSendsNoEmptyText() throws {
    var translator = HeadlessTranslator()
    let image = AgentImage(mediaType: "image/jpeg", data: Data([0xFF, 0xD8]))

    let line = try #require(translator.lines(for: .message("", images: [image])).first)

    #expect(
      WireJSON.parse(line: line)?["message"]?["content"] == [
        ["type": "image", "source": ["type": "base64", "media_type": "image/jpeg", "data": "/9g="]]
      ]
    )
  }

  @Test(arguments: [
    ClaudeWireMessage.ToolResult(callID: "toolu_1", isError: true),
    ClaudeWireMessage.ToolResult(callID: "toolu_1", isError: false, structuredResult: ["success": false]),
  ])
  func aToDoToolThatFailedOrRefusedReportsNoChange(result: ClaudeWireMessage.ToolResult) {
    var translator = HeadlessTranslator()
    _ = translator.events(for: Self.call("toolu_1", "TaskUpdate", input: ["taskId": "1", "status": "completed"]))

    #expect(
      translator.events(for: .toolResults([result])) == [.toolEnded(callID: "toolu_1", succeeded: !result.isError)]
    )
  }

  @Test func aToDoChangeIsReportedOnceWhenItsToolSucceeds() {
    var translator = HeadlessTranslator()
    let todos: WireJSON = ["todos": [["content": "First", "status": "pending"]]]
    let succeeded = ClaudeWireMessage.toolResults([ClaudeWireMessage.ToolResult(callID: "toolu_1", isError: false)])
    _ = translator.events(for: Self.call("toolu_1", "TodoWrite", input: todos))

    #expect(
      translator.events(for: succeeded) == [
        .toolEnded(callID: "toolu_1", succeeded: true), .toDoChanged(reportJSON: todos.encodedLine),
      ]
    )
    #expect(translator.events(for: succeeded) == [.toolEnded(callID: "toolu_1", succeeded: true)])
  }

  @Test func aNewTaskWhoseResultCarriesNoReportIsNotReported() {
    var translator = HeadlessTranslator()
    _ = translator.events(for: Self.call("toolu_1", "TaskCreate", input: ["subject": "First job"]))

    #expect(
      translator.events(for: .toolResults([ClaudeWireMessage.ToolResult(callID: "toolu_1", isError: false)]))
        == [.toolEnded(callID: "toolu_1", succeeded: true)]
    )
  }

  @Test func onlyATaskThatStartedAsASubAgentEndsAsOne() {
    var translator = HeadlessTranslator()
    let subagent = AgentSubagent(id: "agent-7", type: "Explore")

    #expect(translator.events(for: .taskEnded(id: "shell-3")).isEmpty)
    #expect(translator.events(for: .subagentStarted(subagent)) == [.subagentStarted(subagent)])
    #expect(translator.events(for: .taskEnded(id: "agent-7")) == [.subagentEnded(id: "agent-7")])
    #expect(translator.events(for: .taskEnded(id: "agent-7")).isEmpty)
  }

  @Test func backgroundWorkIsReportedOnlyWhenItStartsAndWhenItsLastTaskEnds() {
    var translator = HeadlessTranslator()

    let noneYet = translator.events(for: .backgroundTasksChanged(isWorkRunning: false))
    let firstStarts = translator.events(for: .backgroundTasksChanged(isWorkRunning: true))
    let anotherStarts = translator.events(for: .backgroundTasksChanged(isWorkRunning: true))
    let lastEnds = translator.events(for: .backgroundTasksChanged(isWorkRunning: false))

    #expect(noneYet.isEmpty)
    #expect(firstStarts == [.backgroundWorkChanged(isRunning: true)])
    #expect(anotherStarts.isEmpty)
    #expect(lastEnds == [.backgroundWorkChanged(isRunning: false)])
  }

  @Test func endingTheSessionSendsNoLine() {
    var translator = HeadlessTranslator()

    #expect(translator.lines(for: .endSession).isEmpty)
  }
}
