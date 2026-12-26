import ClaudeMortise
import Foundation
import Testing

@testable import ClaudeMortiseHeadless

struct HeadlessRecordingTests {
  static let touchCommand = "touch /tmp/rig/project/made-by-fake.txt"
  static let fakeReply = "Hello from the fake model. Second sentence here. "
  static let questions = [
    AgentQuestion(
      question: "Which fruit?",
      header: "Fruit",
      options: [
        AgentQuestionOption(label: "Apple", detail: "Red"), AgentQuestionOption(label: "Cherry", detail: "Small"),
      ],
      allowsSeveral: false
    ),
    AgentQuestion(
      question: "Which sizes?",
      header: "Sizes",
      options: [AgentQuestionOption(label: "Small", detail: "S"), AgentQuestionOption(label: "Large", detail: "L")],
      allowsSeveral: true
    ),
  ]
  static let plan = "# Plan\n\n1. Do the thing\n2. Check it\n"

  @Test func startUpReportsTheSessionThenItsModelEffortAndRemoteControl() throws {
    let events = try Recording(named: "text").eventsWhenTheEngineSends([.message("SCENARIO:text go")])

    guard case .started(let start) = events.first else {
      Issue.record("The first event was \(String(describing: events.first))")
      return
    }

    #expect(start.permissionMode == "default")
    #expect(start.models.count == 5)
    #expect(
      start.models.first
        == AgentModelChoice(
          id: "default",
          resolvedID: "claude-opus-5-5",
          name: "Default (recommended)",
          effortLevels: ["low", "medium", "high", "xhigh", "max"]
        )
    )
    #expect(start.commands.count == 44)
    #expect(
      start.commands.first
        == AgentCommandChoice(
          name: "compact",
          summary: "Free up context by summarizing the conversation so far",
          argumentHint: "<optional custom summarization instructions>"
        )
    )
    #expect(
      events.dropFirst().prefix(3) == [
        .modelChanged("claude-opus-5-5"), .effortChanged("medium"), .remoteControlChanged(.off),
      ])
  }

  @Test func aReplyGrowsAsItStreamsThenCompletesUnderTheSameID() throws {
    let events = try Recording(named: "text").eventsWhenTheEngineSends([.message("SCENARIO:text go")])

    let replyID = "msg_fixture_05/0"
    let textsSoFar = [
      "Hello ", "Hello from ", "Hello from the ", "Hello from the fake ", "Hello from the fake model. ",
      "Hello from the fake model. Second ", "Hello from the fake model. Second sentence ", Self.fakeReply,
    ]
    let streaming = textsSoFar.map { text in
      AgentSessionEvent.replyText(AgentReplyText(id: replyID, text: text, isComplete: false))
    }

    #expect(
      events.afterStartUp
        == [.statusChanged(.busy)] + streaming + [
          .replyText(AgentReplyText(id: replyID, text: Self.fakeReply, isComplete: true)),
          .turnEnded(.completed),
          .statusChanged(.idle),
        ]
    )
  }

  @Test func aCommandWaitsForPermissionThenRuns() throws {
    let events = try Recording(named: "bash").eventsWhenTheEngineSends(
      [.message("SCENARIO:bash go")], answering: Answer.permission(.allowOnce)
    )

    #expect(
      events.afterStartUp.withoutTextStillStreaming == [
        .statusChanged(.busy),
        .replyText(AgentReplyText(id: "msg_fixture_06/0", text: "Running a command. ", isComplete: true)),
        .toolStarted(AgentToolCall(id: "toolu_fixture_04", name: "Bash", detail: Self.touchCommand)),
        .statusChanged(.needsInput),
        .permissionRequested(
          AgentPermissionRequest(
            id: "4a41ef61-6d5a-428d-ab63-caa1e7e199c3",
            toolCallID: "toolu_fixture_04",
            toolName: "Bash",
            detail: Self.touchCommand,
            alwaysAllowRules: ["Bash(\(Self.touchCommand))"]
          )
        ),
        .statusChanged(.busy),
        .toolEnded(callID: "toolu_fixture_04", succeeded: true),
        .replyText(AgentReplyText(id: "msg_fixture_07/0", text: "All done. ", isComplete: true)),
        .turnEnded(.completed),
        .statusChanged(.idle),
      ]
    )
  }

  @Test func allowingAlwaysMeansTheSameCommandIsNotAskedAgain() throws {
    let events = try Recording(named: "bash-always").eventsWhenTheEngineSends(
      [.message("SCENARIO:bash go"), .message("SCENARIO:bash again")], answering: Answer.permission(.allowAlways)
    )

    #expect(events.count { $0.isPermissionRequest } == 1)
    #expect(
      events.filter(\.isToolEvent) == [
        .toolStarted(AgentToolCall(id: "toolu_fixture_13", name: "Bash", detail: Self.touchCommand)),
        .toolEnded(callID: "toolu_fixture_13", succeeded: true),
        .toolStarted(AgentToolCall(id: "toolu_fixture_14", name: "Bash", detail: Self.touchCommand)),
        .toolEnded(callID: "toolu_fixture_14", succeeded: true),
      ]
    )
  }

  @Test func stoppingWithdrawsAnOpenPermissionRequest() throws {
    let events = try Recording(named: "bash-hold").eventsWhenTheEngineSends([.message("SCENARIO:bash go"), .stopTurn])

    #expect(
      events.afterStartUp.withoutTextStillStreaming.suffix(5) == [
        .requestWithdrawn(requestID: "607f2d9e-7e03-4fdf-847a-34ac6f2d55c7"),
        .statusChanged(.busy),
        .toolEnded(callID: "toolu_fixture_05", succeeded: false),
        .turnEnded(.stopped),
        .statusChanged(.idle),
      ]
    )
  }

  @Test func denyingStopsTheTurnAndTheNextMessageStillRuns() throws {
    let events = try Recording(named: "bash-deny-stop").eventsWhenTheEngineSends(
      [.message("SCENARIO:bash go"), .message("SCENARIO:text after the denial")], answering: Answer.permission(.deny)
    )

    #expect(
      events.afterStartUp.withoutTextStillStreaming.suffix(8) == [
        .statusChanged(.busy),
        .toolEnded(callID: "toolu_fixture_06", succeeded: false),
        .turnEnded(.stopped),
        .statusChanged(.idle),
        .statusChanged(.busy),
        .replyText(AgentReplyText(id: "msg_fixture_10/0", text: "All done. ", isComplete: true)),
        .turnEnded(.completed),
        .statusChanged(.idle),
      ]
    )
  }

  @Test func aQuestionIsAskedOnceAndItsAnswerLetsTheTurnFinish() throws {
    let picks = ["Which fruit?": ["Cherry"], "Which sizes?": ["Small", "Large"]]
    let events = try Recording(named: "question").eventsWhenTheEngineSends(
      [.message("SCENARIO:question go")], answering: Answer.question(.answered(optionLabelsByQuestion: picks))
    )

    let inputJSON =
      #"{"questions":["#
      + #"{"header":"Fruit","multiSelect":false,"options":["#
      + #"{"description":"Red","label":"Apple"},{"description":"Small","label":"Cherry"}],"#
      + #""question":"Which fruit?"},"#
      + #"{"header":"Sizes","multiSelect":true,"options":["#
      + #"{"description":"S","label":"Small"},{"description":"L","label":"Large"}],"#
      + #""question":"Which sizes?"}]}"#

    #expect(
      events.afterStartUp.withoutTextStillStreaming == [
        .statusChanged(.busy),
        .statusChanged(.needsInput),
        .questionAsked(
          AgentQuestionRequest(
            id: "1fabe3f7-c380-4c7b-949c-ec38e0631fd2", questions: Self.questions, inputJSON: inputJSON
          )
        ),
        .statusChanged(.busy),
        .replyText(AgentReplyText(id: "msg_fixture_12/0", text: "All done. ", isComplete: true)),
        .turnEnded(.completed),
        .statusChanged(.idle),
      ]
    )
  }

  @Test func decliningAQuestionStopsTheTurn() throws {
    let events = try Recording(named: "question-decline").eventsWhenTheEngineSends(
      [.message("SCENARIO:question go")], answering: Answer.question(.declined)
    )

    #expect(events.suffix(3) == [.statusChanged(.busy), .turnEnded(.stopped), .statusChanged(.idle)])
  }

  @Test func anApprovedPlanLeavesPlanModeAndTheTurnFinishes() throws {
    let events = try Recording(named: "plan").eventsWhenTheEngineSends(
      [.message("SCENARIO:plan go")], answering: Answer.plan(.approved)
    )

    #expect(
      events.afterStartUp.withoutTextStillStreaming == [
        .statusChanged(.busy),
        .toolStarted(AgentToolCall(id: "toolu_fixture_16", name: "Write", detail: "scenario-plan-go-sunny-robin.md")),
        .toolEnded(callID: "toolu_fixture_16", succeeded: true),
        .statusChanged(.needsInput),
        .planProposed(AgentPlanProposal(id: "41be1c74-deab-43fc-a1db-6e283e683dbe", plan: Self.plan)),
        .statusChanged(.busy),
        .permissionModeChanged("default"),
        .replyText(AgentReplyText(id: "msg_fixture_39/0", text: "All done. ", isComplete: true)),
        .turnEnded(.completed),
        .statusChanged(.idle),
      ]
    )
  }

  @Test func revisingAPlanLetsClaudeCarryOnWithTheNote() throws {
    let events = try Recording(named: "plan-reject").eventsWhenTheEngineSends(
      [.message("SCENARIO:plan go")], answering: Answer.plan(.revise(note: "Make the plan shorter."))
    )

    #expect(
      events.withoutTextStillStreaming.suffix(4) == [
        .statusChanged(.busy),
        .replyText(AgentReplyText(id: "msg_fixture_43/0", text: "All done. ", isComplete: true)),
        .turnEnded(.completed),
        .statusChanged(.idle),
      ]
    )
  }

  @Test func rejectingAPlanStopsTheTurn() throws {
    let events = try Recording(named: "plan-reject-stop").eventsWhenTheEngineSends(
      [.message("SCENARIO:plan go"), .message("SCENARIO:text after the denial")], answering: Answer.plan(.rejected)
    )

    #expect(events.count { $0 == .turnEnded(.stopped) } == 1)
    #expect(events.suffix(2) == [.turnEnded(.completed), .statusChanged(.idle)])
  }

  @Test func stoppingMidReplyKeepsTheTextSoFarAndTheNextMessageStillRuns() throws {
    let events = try Recording(named: "interrupt").eventsWhenTheEngineSends(
      [.message("SCENARIO:slow please"), .stopTurn, .message("SCENARIO:text after interrupt")]
    )

    #expect(
      events.afterStartUp.withoutTextStillStreaming == [
        .statusChanged(.busy),
        .replyText(
          AgentReplyText(id: "msg_fixture_21/0", text: String(repeating: "word ", count: 12), isComplete: true)
        ),
        .turnEnded(.stopped),
        .statusChanged(.idle),
        .statusChanged(.busy),
        .replyText(AgentReplyText(id: "msg_fixture_22/0", text: Self.fakeReply, isComplete: true)),
        .turnEnded(.completed),
        .statusChanged(.idle),
      ]
    )
  }

  @Test func aSubAgentIsReportedFromItsStartToItsEndAndItsOwnWordsStayOutOfTheConversation() throws {
    let events = try Recording(named: "agent").eventsWhenTheEngineSends([.message("SCENARIO:agent go")])

    #expect(
      events.afterStartUp.withoutTextStillStreaming == [
        .statusChanged(.busy),
        .toolStarted(AgentToolCall(id: "toolu_fixture_12", name: "Task", detail: "Sub job")),
        .backgroundWorkChanged(isRunning: true),
        .subagentStarted(AgentSubagent(id: "a2a5fa477ccab4929", type: "general-purpose")),
        .toolEnded(callID: "toolu_fixture_12", succeeded: true),
        .replyText(AgentReplyText(id: "msg_fixture_24/0", text: "All done. ", isComplete: true)),
        .turnEnded(.completed),
        .subagentEnded(id: "a2a5fa477ccab4929"),
        .backgroundWorkChanged(isRunning: false),
        .replyText(AgentReplyText(id: "msg_fixture_26/0", text: "ok ", isComplete: true)),
        .turnEnded(.completed),
        .statusChanged(.idle),
      ]
    )
  }

  @Test func aCommandLeftRunningIsBackgroundWorkUntilItEndsAndOnlyThenDoesClaudeReportBack() throws {
    let events = try Recording(named: "background-command").eventsWhenTheEngineSends(
      [.message("SCENARIO:bg go"), .message("SCENARIO:text while it runs")]
    )

    #expect(
      events.afterStartUp.withoutTextStillStreaming == [
        .statusChanged(.busy),
        .toolStarted(AgentToolCall(id: "toolu_fixture_01", name: "Bash", detail: "sleep 12; echo recorded")),
        .backgroundWorkChanged(isRunning: true),
        .toolEnded(callID: "toolu_fixture_01", succeeded: true),
        .replyText(AgentReplyText(id: "msg_fixture_02/0", text: "All done. ", isComplete: true)),
        .turnEnded(.completed),
        .statusChanged(.idle),
        .statusChanged(.busy),
        .replyText(AgentReplyText(id: "msg_fixture_03/0", text: Self.fakeReply, isComplete: true)),
        .turnEnded(.completed),
        .statusChanged(.idle),
        .backgroundWorkChanged(isRunning: false),
        .statusChanged(.busy),
        .replyText(AgentReplyText(id: "msg_fixture_04/0", text: "ok ", isComplete: true)),
        .turnEnded(.completed),
        .statusChanged(.idle),
      ]
    )
  }

  @Test func aNewTaskIsReportedAsClaudeCodeSavedItAndAChangeAsItWasAskedFor() throws {
    let events = try Recording(named: "taskupdate").eventsWhenTheEngineSends([.message("SCENARIO:taskupdate go")])

    #expect(
      events.compactMap(\.toDoReport) == [
        ["task": ["id": "1", "subject": "First job", "description": "Do the first job"]],
        ["taskId": "1", "status": "in_progress"],
      ]
    )
    #expect(
      events.filter(\.isToolEvent) == [
        .toolStarted(AgentToolCall(id: "toolu_fixture_04", name: "TaskCreate", detail: "Do the first job")),
        .toolEnded(callID: "toolu_fixture_04", succeeded: true),
        .toolStarted(AgentToolCall(id: "toolu_fixture_05", name: "TaskUpdate")),
        .toolEnded(callID: "toolu_fixture_05", succeeded: true),
      ]
    )
  }

  @Test func aToDoListClaudeCodeRefusedToWriteIsNotReported() throws {
    let events = try Recording(named: "todo").eventsWhenTheEngineSends([.message("SCENARIO:todo go")])

    #expect(events.compactMap(\.toDoReport).isEmpty)
    #expect(events.contains(.toolEnded(callID: "toolu_fixture_01", succeeded: false)))
  }

  @Test func anImageGoesToClaudeBesideTheWords() throws {
    let pixel = try #require(
      Data(
        base64Encoded:
          "iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAYAAAAfFcSJAAAADUlEQVR42mP8z8BQDwAEhQGAhKmMIQAAAABJRU5ErkJggg=="
      )
    )

    let events = try Recording(named: "image").eventsWhenTheEngineSends([
      .message("SCENARIO:text what is in this picture", images: [AgentImage(mediaType: "image/png", data: pixel)])
    ])

    #expect(events.last(where: \.isTurnEnd) == .turnEnded(.completed))
  }

  @Test func takingBackAMessageBeforeAnyReplyStopsItsTurnThenCutsItFromTheConversation() throws {
    let events = try Recording(named: "takeback").eventsWhenTheEngineSends([
      .message("SCENARIO:text the first turn"), .message("SCENARIO:stall please"), .takeBackMessage,
      .message("SCENARIO:text after the take-back"),
    ])

    #expect(events.filter(\.isTurnEnd) == [.turnEnded(.completed), .turnEnded(.stopped), .turnEnded(.completed)])
  }

  @Test func aMessageSentDuringATurnIsCutWhenTakenBackInItsOwnTurn() throws {
    let events = try Recording(named: "queued-takeback").eventsWhenTheEngineSends([
      .message("SCENARIO:slow please"), .message("SCENARIO:stall please"), .takeBackMessage,
      .message("SCENARIO:text after the take-back"),
    ])

    #expect(
      events.filter { $0.isMessageTakenUp || $0.isTurnEnd } == [
        .messageTakenUp("SCENARIO:slow please", opensTurn: true), .turnEnded(.completed),
        .messageTakenUp("SCENARIO:stall please", opensTurn: true), .turnEnded(.stopped),
        .messageTakenUp("SCENARIO:text after the take-back", opensTurn: true), .turnEnded(.completed),
      ]
    )
  }

  @Test func takingBackAMessageClaudeAlreadyAnsweredStillLetsTheNextMessageRun() throws {
    let events = try Recording(named: "takeback-answered").eventsWhenTheEngineSends([
      .message("SCENARIO:text the first turn"), .message("SCENARIO:slow please"), .takeBackMessage,
      .message("SCENARIO:text after the take-back"),
    ])

    #expect(events.filter(\.isTurnEnd) == [.turnEnded(.completed), .turnEnded(.stopped), .turnEnded(.completed)])
  }

  @Test func anAPIErrorFailsTheTurnWithClaudeCodesMessage() throws {
    let events = try Recording(named: "apierror").eventsWhenTheEngineSends([.message("SCENARIO:apierror go")])

    #expect(
      events.afterStartUp == [
        .statusChanged(.busy),
        .turnEnded(.failed(message: "API Error: 400 You have hit your usage limit (fake).")),
        .statusChanged(.idle),
      ]
    )
  }

  @Test(arguments: [
    ("signed-out", "Not logged in · Please run /login"),
    (
      "sign-in-refused",
      "Failed to authenticate. API Error: 401 OAuth token has expired. "
        + "Please obtain a new token or refresh your existing token."
    ),
  ])
  func aTurnClaudeWasNotSignedInForSaysSo(recording: String, message: String) throws {
    let events = try Recording(named: recording).eventsWhenTheEngineSends([.message("Hello")])

    #expect(events.filter(\.isTurnEnd) == [.turnEnded(.signInRefused(message: message))])
  }

  @Test func aRefusedPermissionModeIsReportedAndEveryOtherOneAskedForIsAnswered() throws {
    let events = try Recording(named: "permission-refused").eventsWhenTheEngineSends([
      .setPermissionMode("bypassPermissions"),
      .setPermissionMode("plan"),
      .setPermissionMode("plan"),
    ])

    #expect(
      events.afterStartUp == [
        .permissionModeRefused("bypassPermissions"),
        .permissionModeChanged("plan"),
        .permissionModeChanged("plan"),
      ]
    )
  }

  @Test func settingsChangesAreReportedBackOnce() throws {
    let events = try Recording(named: "settings").eventsWhenTheEngineSends([
      .setModel("claude-haiku-5-5"),
      .setEffort("low"),
      .setPermissionMode("plan"),
      .rename("Fix the widget"),
      .message("SCENARIO:text one"),
    ])

    #expect(
      events.withoutTextStillStreaming == [
        .modelChanged("claude-opus-5-5"),
        .effortChanged("medium"),
        .remoteControlChanged(.off),
        .effortChanged("low"),
        .permissionModeChanged("plan"),
        .renamed("Fix the widget"),
        .modelChanged("claude-haiku-5-5"),
        .statusChanged(.busy),
        .replyText(AgentReplyText(id: "msg_fixture_28/0", text: Self.fakeReply, isComplete: true)),
        .turnEnded(.completed),
        .statusChanged(.idle),
      ]
    )
  }

  @Test func aSessionStartedWithANameReportsIt() throws {
    let events = try Recording(named: "named").eventsWhenTheEngineSends([.message("SCENARIO:named go")])

    #expect(events.first == .renamed("Fix the login bug"))
  }

  @Test func readingUsageWithNoPlanReportsNoLimits() throws {
    let events = try Recording(named: "usage").eventsWhenTheEngineSends([.message("SCENARIO:text one"), .readUsage])

    #expect(
      events.afterStartUp.withoutTextStillStreaming == [
        .statusChanged(.busy),
        .replyText(AgentReplyText(id: "msg_fixture_01/0", text: Self.fakeReply, isComplete: true)),
        .turnEnded(.completed),
        .statusChanged(.idle),
      ]
    )
  }

  @Test func twoMessagesSentTogetherEachGetTheirOwnTurn() throws {
    let events = try Recording(named: "two-turns").eventsWhenTheEngineSends([
      .message("SCENARIO:text first"), .message("SCENARIO:text queued second"),
    ])

    #expect(
      events.afterStartUp.withoutTextStillStreaming == [
        .statusChanged(.busy),
        .replyText(AgentReplyText(id: "msg_fixture_29/0", text: Self.fakeReply, isComplete: true)),
        .turnEnded(.completed),
        .replyText(AgentReplyText(id: "msg_fixture_30/0", text: Self.fakeReply, isComplete: true)),
        .turnEnded(.completed),
        .statusChanged(.idle),
      ]
    )
  }

  @Test func aMessageSentWhileAToolRunsJoinsTheRunningTurn() throws {
    let events = try Recording(named: "message-joins-turn").eventsWhenTheEngineSends(
      [.message("SCENARIO:bashslow go"), .message("SCENARIO:text sent in the middle")],
      answering: Answer.permission(.allowOnce)
    )

    #expect(
      events.filter { $0.isMessageStep || $0.isToolEvent || $0.isTurnEnd } == [
        .messageReceived("SCENARIO:bashslow go"),
        .messageTakenUp("SCENARIO:bashslow go", opensTurn: true),
        .toolStarted(AgentToolCall(id: "toolu_fixture_01", name: "Bash", detail: "sleep 4; touch made.txt")),
        .messageReceived("SCENARIO:text sent in the middle"),
        .toolEnded(callID: "toolu_fixture_01", succeeded: true),
        .messageTakenUp("SCENARIO:text sent in the middle", opensTurn: false),
        .turnEnded(.completed),
      ]
    )
  }
}

enum Answer {
  static func permission(_ answer: AgentPermissionAnswer) -> (AgentSessionEvent) -> AgentSessionCommand? {
    { event in
      guard case .permissionRequested(let request) = event else { return nil }

      return .answerPermission(requestID: request.id, answer)
    }
  }

  static func question(_ answer: AgentQuestionAnswer) -> (AgentSessionEvent) -> AgentSessionCommand? {
    { event in
      guard case .questionAsked(let request) = event else { return nil }

      return .answerQuestion(requestID: request.id, answer)
    }
  }

  static func plan(_ answer: AgentPlanAnswer) -> (AgentSessionEvent) -> AgentSessionCommand? {
    { event in
      guard case .planProposed(let proposal) = event else { return nil }

      return .answerPlan(requestID: proposal.id, answer)
    }
  }
}

extension AgentSessionEvent {
  var isPermissionRequest: Bool {
    if case .permissionRequested = self { true } else { false }
  }

  var isToolEvent: Bool {
    switch self {
    case .toolStarted, .toolEnded: true
    default: false
    }
  }

  var isMessageTakenUp: Bool {
    if case .messageTakenUp = self { true } else { false }
  }

  var isMessageStep: Bool {
    if case .messageReceived = self { true } else { isMessageTakenUp }
  }

  var isTurnEnd: Bool {
    if case .turnEnded = self { true } else { false }
  }

  var toDoReport: WireJSON? {
    guard case .toDoChanged(let reportJSON) = self else { return nil }

    return WireJSON.parse(line: reportJSON)
  }
}
