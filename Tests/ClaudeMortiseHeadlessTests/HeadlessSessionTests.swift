import ClaudeMortise
import Foundation
import Testing

@testable import ClaudeMortiseHeadless

struct HeadlessSessionTests {
  struct Harness {
    var session: AgentSession
    var claudeSays: AsyncStream<LineProcessOutput>.Continuation
    var written: AsyncStream<String>
    var terminated: AsyncStream<Void>
    var launched: AsyncStream<LineProcessLaunch>
    var notedAsAnswered: AsyncStream<String>
  }

  static let launch = AgentSessionLaunch(
    workingDirectory: URL(filePath: "/tmp/project"), model: "claude-haiku-5-5",
    replyTool: AgentReplyTool(name: "mcp__chat__reply", textArgument: "message"),
    questionToolName: "mcp__chat__ask", toolsReportedWithTheirInput: ["mcp__chat__close"]
  )
  static let messageID = "11111111-1111-4111-8111-111111111111"
  static let messageTakenUp =
    #"{"type":"command_lifecycle","command_uuid":"11111111-1111-4111-8111-111111111111","state":"started"}"#
  static let running = #"{"type":"system","subtype":"session_state_changed","state":"running"}"#
  static let completedTurn = #"{"type":"result","subtype":"success","is_error":false,"terminal_reason":"completed"}"#

  static let callOfTheReplyTool =
    #"{"type":"assistant","message":{"id":"msg_1","content":[{"type":"tool_use","id":"toolu_1","#
    + #""name":"mcp__chat__reply","input":{"message":"Here they are."}}]}}"#

  static let callOfTheQuestionTool =
    #"{"type":"control_request","request_id":"req-3","request":{"subtype":"can_use_tool","#
    + #""tool_name":"mcp__chat__ask","tool_use_id":"toolu_2","input":{"questions":[]}}}"#
  static let callOfTheClosingTool =
    #"{"type":"assistant","message":{"id":"msg_2","content":[{"type":"tool_use","id":"toolu_3","#
    + #""name":"mcp__chat__close","input":{"answers":{}}}]}}"#

  static let clear = #"{"type":"conversation_reset","trigger":"clear"}"#

  static func turnOpening(underConversation conversationID: String) -> String {
    #"{"type":"system","subtype":"init","model":"claude-opus-5-5","session_id":"\#(conversationID)"}"#
  }

  static func ask(_ requestID: String) -> String {
    #"{"type":"control_request","request_id":"\#(requestID)","request":"#
      + #"{"subtype":"can_use_tool","tool_name":"Bash","tool_use_id":"toolu_\#(requestID)","input":{"command":"ls"}}}"#
  }

  static func harness(
    joiningARunningSession joinsARunningSession: Bool = false, answeredAskIDs: [String] = []
  ) -> Harness {
    let (output, claudeSays) = AsyncStream<LineProcessOutput>.makeStream()
    let (written, writes) = AsyncStream<String>.makeStream()
    let (terminated, terminations) = AsyncStream<Void>.makeStream()
    let (launched, launches) = AsyncStream<LineProcessLaunch>.makeStream()
    let (notedAsAnswered, notes) = AsyncStream<String>.makeStream()

    let processes = LineProcessClient { launch in
      launches.yield(launch)

      return LineProcess(
        output: output,
        write: { writes.yield($0) },
        closeInput: { writes.finish() },
        terminate: { terminations.yield() },
        joinedARunningSession: joinsARunningSession,
        noteAnsweredAsk: { notes.yield($0) },
        answeredAskIDs: { answeredAskIDs }
      )
    }

    return Harness(
      session: .headless(
        launch, processes: processes, inheritedEnvironment: ["SHELL": "/bin/bash"], makeMessageID: { messageID }
      ),
      claudeSays: claudeSays,
      written: written,
      terminated: terminated,
      launched: launched,
      notedAsAnswered: notedAsAnswered
    )
  }

  @Test func startsClaudeFromTheLaunchAndAsksForItsStartUpFacts() async {
    let harness = Self.harness()
    var launched = harness.launched.makeAsyncIterator()
    var written = harness.written.makeAsyncIterator()

    #expect(
      await launched.next() == HeadlessLaunch.process(for: Self.launch, inheritedEnvironment: ["SHELL": "/bin/bash"])
    )
    #expect(await written.next().flatMap(WireJSON.parse)?["request"] == ClaudeWireLine.initialize)
    #expect(await written.next().flatMap(WireJSON.parse)?["request"] == ClaudeWireLine.readSettings)
  }

  @Test func commandsBecomeLinesAndClaudesLinesBecomeEvents() async {
    let harness = Self.harness()
    var written = harness.written.dropFirst(2).makeAsyncIterator()
    var events = harness.session.events.makeAsyncIterator()

    await harness.session.send(.message("Hello"))
    harness.claudeSays.yield(.line("not a line the engine knows"))
    harness.claudeSays.yield(.line(Self.completedTurn))

    #expect(await written.next() == ClaudeWireLine.userMessage("Hello", images: [], id: Self.messageID))
    #expect(await events.next() == .turnEnded(.completed))
  }

  @Test func aCallOfTheReplyToolTheLaunchNamesIsAReply() async {
    let harness = Self.harness()
    var events = harness.session.events.makeAsyncIterator()

    harness.claudeSays.yield(.line(Self.callOfTheReplyTool))

    #expect(
      await events.next() == .replyText(AgentReplyText(id: "toolu_1", text: "Here they are.", isComplete: true))
    )
  }

  @Test func aCallOfTheQuestionToolTheLaunchNamesIsAQuestion() async {
    let harness = Self.harness()
    var events = harness.session.events.makeAsyncIterator()

    harness.claudeSays.yield(.line(Self.callOfTheQuestionTool))

    let request = AgentQuestionRequest(
      id: "req-3", questions: [], toolName: "mcp__chat__ask", inputJSON: #"{"questions":[]}"#
    )
    #expect(await events.next() == .questionAsked(request))
  }

  @Test func aCallOfAToolTheLaunchWantsInFullIsReportedWithItsInput() async {
    let harness = Self.harness()
    var events = harness.session.events.makeAsyncIterator()

    harness.claudeSays.yield(.line(Self.callOfTheClosingTool))

    let call = AgentToolCall(id: "toolu_3", name: "mcp__chat__close", inputJSON: #"{"answers":{}}"#)
    #expect(await events.next() == .toolStarted(call))
  }

  @Test func aTakenBackMessageIsCutOnceItsStoppedTurnHasEnded() async {
    let harness = Self.harness()
    var written = harness.written.dropFirst(3).makeAsyncIterator()
    var events = harness.session.events.makeAsyncIterator()

    await harness.session.send(.message("Hello"))
    harness.claudeSays.yield(.line(Self.messageTakenUp))
    harness.claudeSays.yield(.line(Self.running))
    #expect(await events.next() == .messageTakenUp("Hello", opensTurn: true))
    #expect(await events.next() == .statusChanged(.busy))

    await harness.session.send(.takeBackMessage)
    harness.claudeSays.yield(.line(Self.completedTurn))

    #expect(await written.next().flatMap(WireJSON.parse)?["request"] == ClaudeWireLine.interrupt)
    #expect(
      await written.next().flatMap(WireJSON.parse)?["request"] == ClaudeWireLine.takeBack(messageID: Self.messageID)
    )
  }

  @Test func aRequestTheEngineCannotServeIsRefusedSoClaudeCarriesOn() async {
    let harness = Self.harness()
    var written = harness.written.dropFirst(2).makeAsyncIterator()

    harness.claudeSays.yield(
      .line(#"{"type":"control_request","request_id":"req-9","request":{"subtype":"elicitation","message":"?"}}"#)
    )

    #expect(await written.next() == ClaudeWireLine.refusal(requestID: "req-9"))
  }

  @Test func endingClosesClaudesInputAndItsExitEndsTheEvents() async {
    let harness = Self.harness()
    var written = harness.written.dropFirst(2).makeAsyncIterator()
    var events = harness.session.events.makeAsyncIterator()

    await harness.session.send(.endSession)
    harness.claudeSays.yield(.exited(status: 0))
    harness.claudeSays.finish()

    #expect(await written.next() == nil)
    #expect(await events.next() == .ended(.exited(status: 0)))
    #expect(await events.next() == nil)
  }

  @Test(.timeLimit(.minutes(1))) func walkingAwayFromTheEventsTerminatesClaude() async {
    let harness = Self.harness()
    var terminated = harness.terminated.makeAsyncIterator()

    let listening = Task {
      for await _ in harness.session.events {}
    }
    listening.cancel()

    await terminated.next()
  }

  @Test func joiningARunningSessionAsksClaudeNothingAndReportsWhereItStands() async {
    let harness = Self.harness(joiningARunningSession: true, answeredAskIDs: ["ask-1"])
    var written = harness.written.makeAsyncIterator()
    var events = harness.session.events.makeAsyncIterator()

    harness.claudeSays.yield(.lineReadBefore(Self.running))
    harness.claudeSays.yield(.lineReadBefore(Self.ask("ask-1")))
    harness.claudeSays.yield(.lineReadBefore(Self.ask("ask-2")))
    harness.claudeSays.yield(.lineReadBefore(Self.completedTurn))
    harness.claudeSays.yield(.caughtUp)
    harness.claudeSays.yield(.line(Self.completedTurn))

    #expect(await events.next() == .statusChanged(.busy))
    guard case .permissionRequested(let stillOpen) = await events.next() else {
      Issue.record("The ask nobody answered was not reported.")
      return
    }
    #expect(stillOpen.id == "ask-2")
    #expect(await events.next() == .turnEnded(.completed))

    await harness.session.send(.message("Hello"))
    #expect(await written.next() == ClaudeWireLine.userMessage("Hello", images: [], id: Self.messageID))
  }

  @Test func anAppThatJoinsHearsOnlyOfAClearNoAppReadBefore() async {
    let harness = Self.harness(joiningARunningSession: true)
    var events = harness.session.events.makeAsyncIterator()

    harness.claudeSays.yield(.lineReadBefore(Self.clear))
    harness.claudeSays.yield(.lineReadBefore(Self.turnOpening(underConversation: "second")))
    harness.claudeSays.yield(.caughtUp)
    harness.claudeSays.yield(.line(Self.clear))
    harness.claudeSays.yield(.line(Self.turnOpening(underConversation: "third")))

    #expect(await events.next() == .modelChanged("claude-opus-5-5"))
    #expect(await events.next() == .conversationStartedAfresh(id: "third"))
  }

  @Test func anAnswerIsNotedSoAnAppThatJoinsLaterDoesNotAskAgain() async {
    let harness = Self.harness()
    var events = harness.session.events.makeAsyncIterator()
    var notedAsAnswered = harness.notedAsAnswered.makeAsyncIterator()

    harness.claudeSays.yield(.line(Self.ask("ask-1")))
    _ = await events.next()

    await harness.session.send(.answerPermission(requestID: "ask-unknown", .allowOnce))
    await harness.session.send(.answerPermission(requestID: "ask-1", .allowOnce))

    #expect(await notedAsAnswered.next() == "ask-1")
  }

  @Test func aProcessThatCannotStartEndsTheSessionWithTheReason() async {
    struct NoSuchShell: LocalizedError {
      var errorDescription: String? { "There is no such shell." }
    }

    let session = AgentSession.headless(
      Self.launch, processes: LineProcessClient { _ in throw NoSuchShell() }, inheritedEnvironment: [:]
    )
    var events = session.events.makeAsyncIterator()

    #expect(await events.next() == .ended(.failedToStart("There is no such shell.")))
    #expect(await events.next() == nil)
  }
}
